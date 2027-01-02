# Upstream Blood Parity Dashboard (`blood-gpu` vs `.local/blood`)

- **Generated:** `2026-12-30T15:32:37Z` | **Oracle:** `blood 0.0.26 (#9278c48e, store vintage #33f2e756)`
- **Scope:** `3,708` `.blood` files (`2,874,654` LOC, `144.13` MiB) across `30` upstream packages
- **Scan time:** GPU batch `2.91s` (lock wait `0.00s`), Oracle `1.54s`, Total `20.10s`
- **Current Parity:** **1/3708** files GPU-compiled (**1** oracle-verified exact runtime match, **3521** exited early on missing `pub fn main`), **0/30** packages GPU-compiled
- These counts, and sections 1 to 4, 6 and 7, are from that date. Section 5 has the current package results.

Blood 0.0.26 assigns the host quote definition ID `7734937836434371375` to `std.Option`. Recheck it with `tests/with_std/quote_enum_record.blood` whenever the reference version changes.

## 1. Suite Scorecard

| Suite | Files (Src / Test) | LOC | Size (MiB) | GPU Compiled | Oracle Match | No-Main Early Exit | Top First Blocker |
|---|---:|---:|---:|---:|---:|---:|---|
| `skills_examples` | 16 (15 / 1) | 1,621 | 0.05 | **1** (6.25%) | 1 | 9 | `test_only_no_main` (9) |
| `examples` | 20 (19 / 1) | 1,994 | 0.08 | **0** (0.00%) | 0 | 17 | `library_no_main` (15) |
| `apps` | 575 (408 / 167) | 415,261 | 18.76 | **0** (0.00%) | 0 | 523 | `library_no_main` (396) |
| `std` | 679 (390 / 289) | 551,782 | 24.80 | **0** (0.00%) | 0 | 624 | `library_no_main` (380) |
| `compiler` | 2,418 (1,133 / 1,285) | 1,903,996 | 100.44 | **0** (0.00%) | 0 | 2348 | `test_only_no_main` (1221) |

## 2. Top First Blockers (by files blocked)

| Rank | First Blocker | Files Blocked | % of Corpus | Raw `blood-gpu` Error Kind |
|---:|---|---:|---:|---|
| 1 | `library_no_main` | 1,918 | 51.7% | `invalid or missing main` |
| 2 | `test_only_no_main` | 1,603 | 43.2% | `invalid or missing main` |
| 3 | `unsupported_item:..` | 82 | 2.2% | `unsupported item or item limit` |
| 4 | `syntax:punct:(` | 25 | 0.7% | `syntax` |
| 5 | `syntax:#` | 11 | 0.3% | `syntax` |
| 6 | `lexer:unbalanced_delimiter` | 9 | 0.2% | `unbalanced delimiter` |
| 7 | `type:std:Bytes` | 8 | 0.2% | `type mismatch` |
| 8 | `syntax:attr:@cli` | 7 | 0.2% | `syntax` |
| 9 | `syntax:mut` | 6 | 0.2% | `syntax` |
| 10 | `type:std:Vec` | 4 | 0.1% | `type mismatch` |
| 11 | `service_or_failure_mismatch` | 4 | 0.1% | `service or failure mismatch` |
| 12 | `unsupported_item:prop` | 4 | 0.1% | `unsupported item or item limit` |
| 13 | `unsupported_item:,` | 4 | 0.1% | `unsupported item or item limit` |
| 14 | `item:priv` | 4 | 0.1% | `unsupported item or item limit` |
| 15 | `syntax:generics` | 3 | 0.1% | `syntax` |
| 16 | `type:std:Map` | 2 | 0.1% | `type mismatch` |
| 17 | `type_mismatch:OsPath` | 2 | 0.1% | `type mismatch` |
| 18 | `type:qualified_std_path` | 2 | 0.1% | `type mismatch` |
| 19 | `syntax:qualified_path` | 2 | 0.1% | `syntax` |
| 20 | `type_mismatch:ClientReactorConfig` | 1 | 0.0% | `type mismatch` |
| 21 | `type_mismatch:Alg` | 1 | 0.0% | `type mismatch` |
| 22 | `type_mismatch:RuleSet` | 1 | 0.0% | `type mismatch` |
| 23 | `type_mismatch:Error` | 1 | 0.0% | `type mismatch` |
| 24 | `type_mismatch:Shell` | 1 | 0.0% | `type mismatch` |
| 25 | `syntax:priv` | 1 | 0.0% | `syntax` |

## 3. Static Upstream Blood Feature Prevalence (All Files)

| Feature | Files Using Feature | % of Corpus | `skills` | `examples` | `apps` | `std` | `compiler` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `namespace` | 3,708 | 100.0% | 16 | 20 | 575 | 679 | 2418 |
| `for_loop` | 3,545 | 95.6% | 14 | 9 | 557 | 665 | 2300 |
| `std_qualified_ref` | 3,468 | 93.5% | 16 | 20 | 564 | 672 | 2196 |
| `priv_visibility` | 3,289 | 88.7% | 3 | 7 | 547 | 616 | 2116 |
| `mut_keyword` | 3,146 | 84.8% | 9 | 6 | 492 | 559 | 2080 |
| `fails_try_qmark` | 3,085 | 83.2% | 15 | 19 | 472 | 518 | 2061 |
| `match_expr` | 2,887 | 77.9% | 5 | 6 | 504 | 482 | 1890 |
| `narrow_int_types` | 2,526 | 68.1% | 5 | 2 | 290 | 489 | 1740 |
| `while_loop` | 2,438 | 65.7% | 6 | 4 | 471 | 465 | 1492 |
| `attributes_at` | 2,284 | 61.6% | 5 | 3 | 369 | 561 | 1346 |
| `string_interp` | 2,057 | 55.5% | 4 | 10 | 342 | 183 | 1518 |
| `needs_provide` | 1,860 | 50.2% | 15 | 20 | 378 | 361 | 1086 |
| `test_block` | 1,739 | 46.9% | 16 | 4 | 155 | 288 | 1276 |
| `const_item` | 1,483 | 40.0% | 4 | 2 | 265 | 312 | 900 |
| `defer_errdefer` | 1,289 | 34.8% | 3 | 6 | 203 | 228 | 849 |
| `generics_angle` | 573 | 15.5% | 3 | 0 | 34 | 119 | 417 |
| `float_types` | 400 | 10.8% | 1 | 2 | 106 | 95 | 196 |
| `extern_ffi` | 391 | 10.5% | 1 | 2 | 20 | 90 | 278 |
| `impl_block` | 288 | 7.8% | 0 | 0 | 28 | 95 | 165 |
| `interface_trait` | 160 | 4.3% | 0 | 0 | 13 | 25 | 122 |
| `unsafe_keyword` | 118 | 3.2% | 0 | 0 | 22 | 10 | 86 |
| `type_alias` | 52 | 1.4% | 0 | 0 | 0 | 13 | 39 |
| `comptime` | 33 | 0.9% | 0 | 0 | 1 | 8 | 24 |

## 4. Standalone Upstream Examples (`ref/blood/skills/blood/examples/`)

| File | LOC | GPU | Oracle Check | Diff Match | First Blocker | Location & Snippet |
|---|---:|---|---|---|---|---|
| `byte_keys.blood` | 57 | FAIL (1) | FAIL | `not_run` | `type:std:Bytes` | L5:51 `pub fn count_words(data: [u8], mut out: std.bytes.Bytes) {` |
| `bytes.blood` | 131 | FAIL (1) | FAIL | `not_run` | `type:std:Map` | L11:12 `index: Map<u64, u64>,` |
| `cli/main.blood` | 47 | FAIL (1) | PASS | `not_run` | `syntax:attr:@cli` | L7:5 `@cli.Command(short: "n", help: "How many times to greet", de` |
| `concurrency.blood` | 61 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L19:1 `namespace example.concurrency` |
| `defer.blood` | 49 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L9:1 `namespace example.defer_demo` |
| `filter.blood` | 59 | FAIL (1) | FAIL | `not_run` | `type:std:Bytes` | L9:45 `pub fn number(src: [u8], mut out: std.bytes.Bytes) {` |
| `hello.blood` | 13 | PASS | PASS | `exact_match` | `PASS` | — |
| `idioms.blood` | 157 | FAIL (1) | FAIL | `not_run` | `test_only_no_main` | L1:1 `namespace skill_idioms` |
| `ints.blood` | 103 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L1:1 `namespace ints_demo` |
| `io.blood` | 84 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L2:1 `namespace io_demo` |
| `kqueue_server.blood` | 364 | FAIL (1) | PASS | `not_run` | `type:std:Bytes` | L30:22 `inbox: std.bytes.Bytes,` |
| `memfs.blood` | 51 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L9:1 `namespace example.memfs` |
| `par_bytes_tests.blood` | 61 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L1:1 `namespace example.par_bytes` |
| `smoke.blood` | 172 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L1:1 `namespace smoke` |
| `top3.blood` | 85 | FAIL (1) | PASS | `not_run` | `type:std:Map` | L7:29 `pub fn totals(text: str) -> Map<str, i64> fails { std.Malfor` |
| `tour.blood` | 127 | FAIL (1) | PASS | `not_run` | `test_only_no_main` | L2:1 `namespace tour` |

## 5. Upstream Packages (`examples/`, `apps/`)

Measured on the sources of this revision (2027-01-02) with `--std ref/blood/std` across all 28 packages in `ref/blood/examples/` (4) and `ref/blood/apps/` (24). `examples/easyracer` and `examples/llm-gateway` sit outside `ref/blood/workspace.blood`, so Blood gets them in a temporary workspace with `pkg/**`. (The earlier 30-package total also included `std` and `compiler`; this section covers the example and application packages only.)

- **Passes `--check`:** 1 (library packages without a runnable `main`, such as `examples/c-host`)
- **Compiles:** 21
- **Runs with same exit code and output as Blood:** 20 in every command tried. `bbat` differs in 2 of 61, both with `--pager`: `std.sys.Signals.open` fails here for every list that isn't empty, so the pager never starts. The commands are not part of this repository.
- **Refused:** 6, each with a later first error than in the revision before
- **Refused by Blood itself:** 0 of 28 (27 pass `blood check` and build with `--dev` and `--release`, 1 without an entry, where only `blood check` ran)

| Suite | Package | Own Files/Lines | All Files/Lines | Uses `std.tasks` | Uses `cli.Command` | Status | First Cause | First Failing Location |
|---|---|---:|---:|---|---|---|---|---|
| `apps` | `bawk2` | 37/27535 | 83/58523 | no | no | compiles; 528 of 528 commands as Blood | — | — |
| `apps` | `bbat` | 23/11215 | 65/35569 | no | yes | compiles; 59 of 61 commands as Blood | — | — |
| `apps` | `bbench` | 18/10079 | 29/19738 | no | yes | refused (1) | `type mismatch` | `apps/bbench/suite.blood:168:9` |
| `apps` | `bcsv` | 8/6563 | 15/11265 | yes | yes | compiles; 79 of 79 commands as Blood | — | — |
| `apps` | `bdev` | 88/50359 | 103/60938 | no | yes | refused (1) | `use of a moved value` | `apps/bdev/bench/tui_stack/run.blood:427:148` |
| `apps` | `bdiff` | 10/2338 | 25/9673 | yes | yes | compiles; 226 of 226 commands as Blood | — | — |
| `apps` | `bdu` | 15/9423 | 59/37828 | yes | yes | compiles; 91 of 91 commands as Blood | — | — |
| `apps` | `bfd` | 12/9370 | 99/63577 | yes | yes | compiles; 54 of 54 commands as Blood | — | — |
| `apps` | `bfzf` | 1/1922 | 3/7212 | yes | yes | compiles; 56 of 56 commands as Blood | — | — |
| `apps` | `bgrep` | 43/30015 | 103/67981 | yes | yes | compiles; 559 of 559 commands as Blood | — | — |
| `apps` | `bhash` | 3/1279 | 3/1279 | yes | yes | compiles; 58 of 58 commands as Blood | — | — |
| `apps` | `bjq` | 60/35471 | 106/66459 | no | yes | compiles; 913 of 913 commands as Blood | — | — |
| `apps` | `blood-loc` | 5/4928 | 19/11906 | yes | yes | compiles; 55 of 55 commands as Blood | — | — |
| `apps` | `blood-sd` | 8/3899 | 54/34887 | no | yes | compiles; 63 of 63 commands as Blood | — | — |
| `apps` | `blood-tools` | 2/1554 | 2/1554 | no | yes | compiles; 27 of 27 commands as Blood | — | — |
| `apps` | `bmd` | 1/391 | 31/22265 | no | yes | compiles; 56 of 56 commands as Blood | — | — |
| `apps` | `bpm` | 11/3838 | 77/43320 | no | yes | compiles; 77 of 77 commands as Blood | — | — |
| `apps` | `bproto` | 4/2124 | 26/14514 | no | no | compiles; 62 of 62 commands as Blood | — | — |
| `apps` | `bsed` | 19/9946 | 65/40934 | no | no | compiles; 58 of 58 commands as Blood | — | — |
| `apps` | `bsort` | 19/10294 | 19/10294 | yes | no | compiles; 54 of 54 commands as Blood | — | — |
| `apps` | `bsqlite` | 1/128 | 148/115035 | no | yes | refused (1) | `type mismatch` | `pkg/bsqlite/sql/bind.blood:743:50` |
| `apps` | `bterm` | 14/20284 | 441/283708 | yes | no | refused (1) | `type mismatch` | `pkg/motion/ease.blood:115:7` |
| `apps` | `btoml` | 1/941 | 18/10703 | no | yes | compiles; 53 of 53 commands as Blood | — | — |
| `apps` | `bwc` | 5/3902 | 5/3902 | yes | yes | compiles; 54 of 54 commands as Blood | — | — |
| `examples` | `c-host` | 1/74 | 1/74 | no | no | checks, not run | — | — |
| `examples` | `c-library` | 1/40 | 1/40 | no | no | compiles; its one program as Blood | — | — |
| `examples` | `easyracer` | 16/591 | 143/101266 | yes | no | refused (1) | `service or failure mismatch` | `examples/easyracer/src/main.blood:42:5` |
| `examples` | `llm-gateway` | 1/763 | 128/101438 | yes | yes | refused (1) | `service or failure mismatch` | `examples/llm-gateway/src/main.blood:676:5` |

## 6. Standard Library Breakdown (`ref/blood/std/`)

| Module | Files (Src / Test) | LOC | GPU Pass | Top Blocker |
|---|---:|---:|---:|---|
| `sys` | 129 (77 / 52) | 95,595 | 0 | `library_no_main` (75) |
| `<root>` | 120 (48 / 72) | 127,118 | 0 | `test_only_no_main` (54) |
| `rt` | 71 (39 / 32) | 87,990 | 0 | `library_no_main` (39) |
| `crypto` | 45 (22 / 23) | 24,004 | 0 | `test_only_no_main` (23) |
| `compress` | 36 (30 / 6) | 32,886 | 0 | `library_no_main` (30) |
| `cli` | 32 (20 / 12) | 25,783 | 0 | `library_no_main` (20) |
| `json` | 29 (17 / 12) | 26,635 | 0 | `library_no_main` (17) |
| `sync` | 25 (13 / 12) | 19,745 | 0 | `library_no_main` (13) |
| `os` | 22 (15 / 7) | 14,466 | 0 | `library_no_main` (15) |
| `text` | 22 (12 / 10) | 9,194 | 0 | `library_no_main` (12) |
| `meta` | 21 (17 / 4) | 12,630 | 0 | `library_no_main` (17) |
| `ffi` | 11 (6 / 5) | 1,214 | 0 | `library_no_main` (6) |
| `test` | 11 (6 / 5) | 6,998 | 0 | `syntax:#` (10) |
| `bind` | 8 (4 / 4) | 4,609 | 0 | `test_only_no_main` (4) |
| `map` | 8 (5 / 3) | 5,192 | 0 | `library_no_main` (5) |
| `math` | 8 (6 / 2) | 4,219 | 0 | `library_no_main` (6) |
| `url` | 8 (8 / 0) | 4,645 | 0 | `library_no_main` (8) |
| `vec` | 8 (4 / 4) | 2,463 | 0 | `library_no_main` (4) |
| `perf` | 7 (4 / 3) | 3,523 | 0 | `library_no_main` (4) |
| `sim` | 7 (3 / 4) | 16,088 | 0 | `library_no_main` (3) |
| `bit` | 6 (3 / 3) | 4,638 | 0 | `library_no_main` (3) |
| `bytes` | 6 (3 / 3) | 4,398 | 0 | `library_no_main` (3) |
| `mem` | 6 (4 / 2) | 2,438 | 0 | `library_no_main` (4) |
| `algebra` | 4 (2 / 2) | 1,142 | 0 | `library_no_main` (2) |
| `btree` | 4 (3 / 1) | 2,321 | 0 | `library_no_main` (3) |
| `enc` | 4 (4 / 0) | 2,899 | 0 | `library_no_main` (4) |
| `parse` | 3 (2 / 1) | 1,193 | 0 | `library_no_main` (2) |
| `path` | 3 (2 / 1) | 1,578 | 0 | `library_no_main` (2) |
| `heap` | 2 (1 / 1) | 1,059 | 0 | `library_no_main` (1) |
| `patch` | 2 (1 / 1) | 143 | 0 | `library_no_main` (1) |
| `tape` | 2 (1 / 1) | 1,417 | 0 | `library_no_main` (1) |
| `ws` | 2 (1 / 1) | 176 | 0 | `library_no_main` (1) |
| `bigint` | 1 (1 / 0) | 778 | 0 | `library_no_main` (1) |
| `cell` | 1 (1 / 0) | 59 | 0 | `library_no_main` (1) |
| `cpu` | 1 (1 / 0) | 70 | 0 | `library_no_main` (1) |
| `hot` | 1 (1 / 0) | 733 | 0 | `library_no_main` (1) |
| `io` | 1 (1 / 0) | 518 | 0 | `library_no_main` (1) |
| `mime` | 1 (1 / 0) | 471 | 0 | `library_no_main` (1) |
| `utf16` | 1 (1 / 0) | 754 | 0 | `library_no_main` (1) |

## 7. Compiler Breakdown (`ref/blood/compiler/`)

| Module | Files (Src / Test) | LOC | GPU Pass | Top Blocker |
|---|---:|---:|---:|---|
| `drive` | 302 (137 / 165) | 301,944 | 0 | `test_only_no_main` (144) |
| `check` | 271 (105 / 166) | 169,699 | 0 | `test_only_no_main` (164) |
| `llvm` | 218 (95 / 123) | 198,785 | 0 | `test_only_no_main` (122) |
| `emit` | 177 (107 / 70) | 168,172 | 0 | `library_no_main` (107) |
| `own` | 150 (74 / 76) | 127,745 | 0 | `test_only_no_main` (76) |
| `query` | 139 (56 / 83) | 157,999 | 0 | `test_only_no_main` (69) |
| `eval` | 115 (52 / 63) | 111,492 | 0 | `test_only_no_main` (61) |
| `drive_core` | 109 (54 / 55) | 99,556 | 0 | `library_no_main` (54) |
| `std_tests` | 97 (0 / 97) | 10,428 | 0 | `test_only_no_main` (96) |
| `link` | 77 (32 / 45) | 49,800 | 0 | `test_only_no_main` (43) |
| `lint` | 66 (36 / 30) | 44,357 | 0 | `library_no_main` (36) |
| `syntax` | 66 (32 / 34) | 33,195 | 0 | `library_no_main` (33) |
| `resolve` | 62 (25 / 37) | 32,783 | 0 | `test_only_no_main` (38) |
| `ingest` | 56 (33 / 23) | 41,501 | 0 | `library_no_main` (33) |
| `cfg` | 55 (31 / 24) | 40,460 | 0 | `library_no_main` (30) |
| `codec` | 55 (28 / 27) | 15,511 | 0 | `library_no_main` (28) |
| `prove` | 47 (28 / 19) | 79,463 | 0 | `library_no_main` (28) |
| `asm` | 44 (23 / 21) | 31,566 | 0 | `library_no_main` (26) |
| `ir` | 40 (21 / 19) | 11,435 | 0 | `test_only_no_main` (19) |
| `codegen` | 34 (19 / 15) | 23,755 | 0 | `library_no_main` (19) |
| `store_v2` | 31 (19 / 12) | 27,487 | 0 | `library_no_main` (19) |
| `bir` | 28 (16 / 12) | 16,000 | 0 | `library_no_main` (15) |
| `dev_arm64` | 23 (16 / 7) | 7,466 | 0 | `library_no_main` (17) |
| `diag` | 23 (13 / 10) | 17,797 | 0 | `library_no_main` (13) |
| `dev_x64` | 22 (13 / 9) | 12,985 | 0 | `library_no_main` (13) |
| `print` | 22 (13 / 9) | 12,575 | 0 | `library_no_main` (13) |
| `find` | 16 (11 / 5) | 18,835 | 0 | `library_no_main` (11) |
| `rewrite` | 14 (9 / 5) | 5,113 | 0 | `library_no_main` (9) |
| `runner` | 14 (7 / 7) | 14,824 | 0 | `library_no_main` (7) |
| `dev` | 13 (10 / 3) | 5,398 | 0 | `library_no_main` (10) |
| `derive` | 11 (5 / 6) | 4,314 | 0 | `test_only_no_main` (6) |
| `lsp` | 10 (6 / 4) | 7,502 | 0 | `library_no_main` (6) |
| `host` | 7 (4 / 3) | 2,586 | 0 | `library_no_main` (3) |
| `<root>` | 2 (2 / 0) | 845 | 0 | `test_only_no_main` (1) |
| `comptime` | 2 (1 / 1) | 623 | 0 | `library_no_main` (1) |

## 8. Known Gaps

An early return skips the loop's heap reset. In a test with one million calls that each copied one two-word item before returning, peak resident memory reached about 23 MiB, the same as with an explicit tuple copy.

Programs in `tests/gaps/` that Blood and `blood-gpu` judge differently. `verify.py` fails when one closes, so this list stays true.

The programs `tests/with_std/vector_*.blood` call std functions that use integer vectors (AES-GCM, ChaCha20-Poly1305, BLAKE3, Argon2, base-N, IDNA and URL). They all compile, and `tests/with_std.py` compares their output and their traps with Blood's.

| Program | Blood | `blood-gpu` | Gap |
|---|---|---|---|
| `std.tasks.all_n` | accepts | rejects | The dispatch and cleanup code needs a full `ScopeFrame`. The native token lacks its hub and aliases `on_exit` with the cancellation address. Moving the result vector also fails independently. |
| `std.tasks.for_n_unordered` | accepts | rejects | Serial cleanup reads a missing `ScopeFrame.hub`. Parallel dispatch writes `.Drain` over the native token address. See `tests/task_frames.py`. |
| `std.tasks.for_n_bounded`, `std.tasks.par_map_dynamic`, `std.tasks.race_n_ok` | accepts | rejects | They set `ScopeFrame.on_exit` for the dispatch, and the native token has no such field: the write would hit its cancellation address. See `tests/task_frames.py`. |
| a field of `ScopeFrame` inside `namespace std.tasks` | accepts | rejects | The native token has two words, `ScopeFrame` twelve fields. The fields are `priv`, so this concerns only std's own test files (`std/tasks_tests.blood`, `std/tasks_det_tests.blood`, `std/tasks_combinators_tests.blood`, `std/tasks_nested_tests.blood`). The version before reads such a field outside the token |
| `row_at` in the compiler's `compiler/ir/intrinsics.blood` | accepts | rejects | Refused with "arena or nesting limit", and only when that source tree is compiled together with the file `match_move_enum_tests`. Four functions call it. A step back: the version before accepts it there |
| `attribute_argument_twice` | rejects | accepts | an attribute is given the same argument twice |
| `attribute_twice` | rejects | accepts | a field has the same attribute twice |
| `channel_release_linear` | rejects | accepts | Channel.release drops what is left in the channel, so an item such as a Shared box, which is linear, needs close_drain |
| `from_other_record`, `from_other_call`, `from_none`, `from_other_lent` | rejects | accepts | a function returns a view of a parameter that its `from { .. }` does not name. The list is not checked against the body; a caller takes the result to show every argument it can come from |
| `returned_view_written`, `returned_slice_source_written` | rejects | accepts | what an ordinary function returns from a `mut` argument may only be read, but it is written here, or the slice that it was cut from is written beside it |
| `closure_refills_capture` | rejects | accepts | a closure moves a captured value and puts a new one in its place. Blood: unsupported closure |
| `derive_clone` | rejects | accepts | Blood refuses a derived Clone, as types clone without one; blood-gpu ignores it |
| `derive_quote_constant_alone` | rejects | accepts | a quote holds one constant and nothing else. In Blood that is its definition, which is no expression |
| `discard_bound_dropped` | rejects | accepts | with T: ?Discard a value of T may be linear, so it must be used up. Blood: linear_not_consumed |
| `enum_default_range` | rejects | accepts | the default of a payload field is out of range, and nothing reads it |
| `inline_callback_twice` | rejects | accepts | a closure parameter used at two places of an @inline function. Blood: block_expand, here it runs twice |
| `intrinsic_in_application` | rejects | accepts | Blood allows @intrinsic only in its own library; blood-gpu accepts it anywhere |
| `layer_let_const_field_path` | rejects | accepts | the let of a layer reads a field of a const that is named through its namespace, `app.sub.KP.n` |
| `lend_returned_view` | rejects | accepts | a slice that a function returned is lent to a `mut` parameter |
| `linear_derived_compare` | rejects | accepts | Blood derives nothing for a linear struct, so it refuses `==` there; here the derive works |
| `linear_enum_match_move` | rejects | accepts | a linear enum is matched with match move |
| `extern_function_not_reached` | rejects | accepts | an operation of an extern service whose C name is that of a `@c_fn` function here. Blood's link fails when nothing else in the program reaches that function, `blood-gpu` calls it |
| `extern_list_of_views` | rejects | accepts | deliberate extension: an extern service takes a list of borrowed byte slices (`[[u8]]`, as `std.os.Libc.writev` declares) |
| `linear_part_of_made` | rejects | accepts | the linear part is taken out of a struct marked linear that was just made, `end(move mq().f)` |
| `linear_part_of_made_let` | rejects | accepts | the same through a local, `let f = mq().f` |
| `linear_match_argument` | rejects | accepts | a match result passed without explicit move to a move parameter |
| `record_break_inner` | rejects | accepts | a record that is not linear leaves its loop or block and shows a list that ends there. Blood: view_escapes |
| `linear_payload_named_part` | rejects | accepts | a linear field is taken out of the payload of a named value, as in `match o { .Ok(p) => close(move p.fd), .. }`. With `match move o` it is refused |
| `linear_payload_named_left` | rejects | accepts | the same where the payload has a second linear field, which is then lost: to take one part of `p` counts as using up all of `o` |
| `linear_payload_beside_read`, `linear_payload_deep_read` | rejects | accepts | a linear record is taken apart in the payload of an enum, and the other arm names an owned part but only reads it |
| `empty_list_before_binding` | accepts | rejects | `if o is .Some(x) && x > 50 { [] } else { .. }`: the condition binds a name, so the empty list comes first |
| `empty_list_first_arm` | accepts | rejects | a match whose first arm is an empty list, while a later arm gives its type |
| `inclusive_range_to_max` | traps (bounds_check) | traps (integer_overflow) | `a[0..=n]` with n the largest u64 traps with integer_overflow; Blood traps with bounds_check |
| `needs_21_services` | accepts | rejects | a function that needs 21 services |
| `number_typed_by_later_use` | accepts | rejects | a number without a type indexes an array before a comparison makes it a u32 |
| `provide_name_if` | accepts | rejects | a local named `provide` before the block of an if is read as the start of a provide block |
| `borrowed_part_opened` | accepts | rejects | `let Box2 { t, .. } = s` on a `mut` parameter, then `let Two { a, b } = t`: t only shows a part of s, but blood-gpu takes a whole local as its owner |
| `vec_typed_later` | accepts | rejects | `let w = Vec.new()` whose element type only a later `w.push(x)` tells |
| `task_slots`, `task_option_take`, `all_n_grown` | accepts | rejects | `std.tasks.all_n`: std's `par_slot_buf_into_vec` returns a local `Vec<T>` out of an arm while T is open, which is refused; without the refusal the programs crash |
| `list_slice_item_number`, `list_slice_item_set_twice`, `list_slice_item_argument` | accepts | rejects | the items of the list `l` have a slice field and show an array or list, `let v = l.view_of_mut()`, then `for h in mut v { h.n = 1 }` or a store into the slice field, or a call `f(mut l[0..])`: "cannot move out of a read parameter". Lists of numbers or of records without a slice work. The state before this one accepted it. Loop over the list itself, `for h in mut l`, or do it in a function with `mut l: [H]` that gets the whole list, `f(mut l)` |
| a view that gets a new value more than about 1,000 statements after its `let` | accepts | rejects | `let s: [u8] = a`, 1,100 statements, `s = p`, `return s`: the walk that looks for what the new value replaces gives up, so the old view still counts. Give the new value a name of its own |
| `view_of_tuple_result` | accepts | rejects | a name bound to the view in a tuple that a call returned, then copied with to_owned |
| `copied_beside_slice_local`, `copied_beside_slice_param` | accepts | rejects | a record that got a slice of a local or of a parameter is moved to another name, or returned where `from` allows it |
| `stored_beside_mut_slice` | accepts | rejects | a function puts a part of one argument into a `mut` record through a local and has a `mut` slice beside it. The record is then taken to show that slice too, so it can not be returned. A step back: the version before accepts it, and also programs that do store the slice |
| `own_value_r_two_both` | accepts | rejects | both slice fields of a record are written over one after the other, and the record returned |
| `own_value_r_defer` | accepts | rejects | a deferred block reads a record that is written over and returned |
| `overwritten_two_half`, `overwritten_two_same`, `overwritten_two_nested` | accepts | rejects | a call returns a record with two slice fields, one or all of them get a new view, and then the old source changes. It works if the whole record is written at once: `h = N { g: G { s: b[..], t: b[..] }, u: b[..] }`. A step back: the version before accepts it, as it does not see that the record shows what the call was given |
| `cursor_slice_two_names_list`, `cursor_slice_two_names_record` | accepts | rejects | a slice comes from a cursor that itself holds a slice (`struct W { dst: [u8] }`), has a second name, one of the two is stored in a list, record, tuple or `Option`, and the other is read afterwards: "value changed while a view of it is live". A step back: the version before accepts it. It works if the second name is taken after the slice is stored, if the number is read before, or if the stored name is the one read on |
| `view_name_ret_plain`, `view_name_ret_again` | accepts | rejects | `let See { o, k } = move r`, then `let y = o`: y only shows the part that o names, but a function that returns a view of it is refused |
| `move_apart_after_end`, `move_apart_gen_option`, `move_apart_gen_record`, `move_apart_inst_doc`, `move_apart_inst_pair`, `move_apart_json_doc`, `move_apart_let_slice`, `move_apart_let_view`, `move_apart_loop`, `move_apart_match_inside`, `move_apart_match_record`, `move_apart_number_left`, `move_apart_owned_out`, `move_apart_param`, `move_apart_option_doc`, `move_apart_linear_let`, `move_apart_linear_match` | accepts | rejects | A value that holds a view is taken apart with `match move` or `let .. = move`: "borrowed view escapes". This is a step back: earlier builds compiled most of these programs, but also invalid ones of the same form, which could then read changed or freed memory. It concerns every program that takes an `Option<std.json.Doc>` apart this way. With `let doc = std.json.Doc.parse(s)?`, in a function that can fail, no pattern is needed and the program compiles (`json_doc_early`) |
| `loop_item_of_temporary_named` | rejects | accepts | an element of a temporary list is moved out of the loop through a second name |
| `match_open_number` | rejects | accepts | a number is matched before its type is known. Blood needs an annotation there; here a later use decides. |
| `struct_default_type` | rejects | accepts | the default of a struct field has the wrong type, and nothing reads it |
| `trait_default_discard` | rejects | accepts | a trait default gives Self, which may be linear, to a type parameter that needs Discard |
| `tuple_literal_spelling` | rejects | accepts | Tuple coverage compares integer spellings, so 1 and 0x1 count as distinct patterns. |
| `unreachable_literal_arm` | rejects | accepts | an arm that repeats a literal of an earlier arm is unreachable, which Blood refuses |
| `move_enum_of_views_out` | accepts | rejects | a payload whose type is an enum with a view is moved out of an owned Option and matched |
| `discarded_match_bare_literal` | accepts | rejects | a match in statement position with a bare literal in one arm and a call in the other |
| `assigned_view_same_block` | rejects | accepts | an assignment gives a local a view of a younger local of the same block. Safe, as nothing reads it after that one ends; Blood reports LenderKilled |
| `assigned_view_same_block_new` | rejects | accepts | the same with a new record instead of a name |
| `copied_beside_field_changed`, `copied_beside_field_moved`, `copied_beside_field_ret`, `copied_beside_field_slot` | rejects | accepts | a list is given for a `[T]` field of a literal, and that field is then copied into another record. The list may be changed or end while the copy is still read |
| `generic_view_vec_blk`, `generic_view_bag_blk`, `generic_view_box_blk` | rejects | accepts | the value of a block is a view, given by a generic call, of a list, record or box that is a local of that block. It is read after the block |
| `copied_beside_field_called`, `copied_beside_field_called_ret` | rejects | accepts | the same where a function returns the record whose `[T]` field is copied |
| `number_view_changed` | rejects | accepts | a record of numbers is held in a `view P` field or an `Option<view P>`, and then the original changes or ends. The numbers were copied, so the program reads the old ones and no freed memory |
| `boxed_view_of_item` | rejects | accepts | a view of an item of a local list, a record of numbers, is put into a Box that leaves the function |
| `stored_view_of_param` | rejects | accepts | a function stores a view of one argument in a `mut` record, as in `h.x = see(r)`. The caller may then give that argument away while the record is still read |
| `stored_item_source_ended`, `stored_item_source_changed` | rejects | accepts | `f(mut x, y)`, where f stores an item of y in x: `a[0] = b[0]`, a field of an item, or the same in a loop. x is not taken to show what that item shows, so it may end or change while x is read. The program reads the old value, or the changed one, and no released memory |
| `overwritten_from_itself_name`, `overwritten_from_itself_call`, `overwritten_from_itself_field` | rejects | accepts | a local or a field gets a value made of what it held, as in `y = y[1..]`. What the old one showed is then no longer followed |
| `overwritten_in_mut_loop` | rejects | accepts | the item of `for h in mut v` gets a new view in a field. The list is not taken to show it |
| `list_item_slice_kept` | rejects | accepts | `for h in mut l { k = h.s }` keeps a slice out of an item past the loop, then its source changes. The name is not taken to show that source, so the program reads the changed value |
| `overwritten_store_two` | rejects | accepts | a slice that lies in a field of one record is stored in a field of another, and the list it shows then ends |
| `own_part_rows_list` | rejects | accepts | a local record owns a `Vec<view str>`, and a slice of that list is returned. What the items show is still there, the list itself has ended |
| `own_part_shown_if` | rejects | accepts | `let h = if .. { b.v } else { b.v }` on a parameter, then a view into h is returned. Blood copies the record there |
| `own_part_shown_match` | rejects | accepts | a match returns a view into the caller's option in one arm and an empty list in the other |
| `behind_cursor_field_self` | rejects | accepts | a record holds a list and a cursor over that list. The list may be changed while a slice from the cursor is still read |
| `behind_cursor_opt_rec_gone` | rejects | accepts | a record holds a view of what was taken out of an Option by `let .Some(x) = ..`. The Option may be emptied while the record is still read |
| `behind_cursor_lasting` | accepts | rejects | a field of a `mut` record gets a slice of another `mut` parameter and is written over before that parameter changes |
| `view_kept_round_loop`, `view_kept_round_loop_field` | rejects | accepts | a loop hands a whole view on, as in `q = p; p = see(v)` or the same with fields, and v changes after the loop. The pass does not see that q shows v by then, so the program reads the changed value: both print 11. With `q = p[0..1]` it is refused |
| `cursor_holder_first_written`, `record_of_many_slices_written` | rejects | accepts | a cursor's result goes into a record, a tuple or a list, then the cursor gives out a second one. What is written through the holder after that is not followed, so the second result may change |
| `cursor_holder_second_read` | accepts | rejects | the same with the holder made after the second result. To put the first one there ends the second one, also when nothing is written through the holder |
| `cursor_list_slot_set` | accepts | rejects | a slot of a list that holds a cursor's result is given a slice of a local list. It is refused as a view that escapes |
| `record_slice_read_written`, `record_slice_read_written_two`, `record_slice_written_two`, `record_slice_written_last`, `record_slice_written_bare` | rejects | accepts | `t.s[0] = 1u8`, where the local record t holds a slice under a name that it was given before. **A parameter that may only be read can be changed this way.** |
| `cloned_view_list_changed`, `copied_out_partscp` | rejects | accepts | a copy made of a list of views or slices is used after the list that they show has changed. The copy counts as a value of its own |
| `cursor_fourth_slice` | accepts | rejects | only the first three slices of a cursor are told apart. What it gives out of a fourth ends with the next change of the cursor |
| `own_value_list_view` | rejects | accepts | a local Vec<view V> is indexed and a view into the item returned; Blood counts the list as shown |
| `own_value_r_some` | rejects | accepts | a pattern takes a record out of a local option, and a view into it is returned |
| `own_value_r_tuple` | rejects | accepts | a tuple is written over by another one of its kind, and its record returned |
| `own_value_r_via3` | rejects | accepts | the old view is kept under a name, written back later and returned |
| `own_value_move_part_build_view` | rejects | accepts | a part that shows something goes through a generic call, and what it shows is put into a new record |
| `assigned_view_of_arm` | rejects | accepts | an assignment in an arm keeps a view of a name of the pattern, whose value is only borrowed. Safe while that value stays as it is |
| `view_copy_local` | rejects | accepts | a view of a local Copy record escapes through an option binding |
| `write_returned_view` | rejects | accepts | a slice that a function returned is written to, which Blood allows only for a `mut` binding |
| `closure_stores_option` | rejects | accepts | a closure stores one captured view in a captured option |
| `closure_stores_tuple` | rejects | accepts | a closure stores one captured view in a captured tuple |
| `closure_writes_through` | rejects | accepts | a closure writes to a slice of the caller through a struct that holds it |
| `write_through_struct` | rejects | accepts | a call writes to a slice of the caller through a struct that holds it |
| `write_through_tuple` | rejects | accepts | a call writes to a slice of the caller through a tuple that holds it |
| `copy_holds_str` | rejects | accepts | `@derive(Copy)` on a struct that holds a str; the pass moves such a value, so only a single use is accepted |
| `copy_holds_struct` | rejects | accepts | the same, holding a struct that is not Copy |
| `copy_holds_owner` | rejects | accepts | the same, holding a struct that holds a str |
| `closure_changes_argument` | rejects | accepts | a closure changes a value while another argument is a field of it that can be copied: the callee sees the change; Blood refuses the call when the callee names that parameter |
| `break_element` | accepts | rejects | break takes an element of a list out of the loop, which Blood allows |
| `clone_generic_recursive` | accepts | rejects | a generic recursive type holding `buf<Self>` has no generated clone function |
| `boolean_pattern_used` | rejects | accepts | A build needs reachability from main to reject a refutable boolean let only in used functions. |
| `number_converted_result_open` | rejects | accepts | a converted number compared with a bare literal before the number has a type; Blood leaves both without one |
| `const_unused_error` | accepts | rejects | Blood never looks at the type of an unused const |
| `copy_bound_17_deep` | accepts | rejects | a Copy bound on a struct nested 17 levels deep |
| `copy_bound_17_structs` | accepts | rejects | a Copy bound on a tuple of 17 structs |
| `copy_distinct_parts` | accepts | rejects | 11 levels need more than 16,384 type slots after the retry. Blood returns 42. |
| `deeper_nesting` | accepts | rejects | literals, calls and matches nested deeper than our stack allows |
| `defer_if_call` | accepts | rejects | a deferred block that ends in an `if` without `else` is refused as a type mismatch |
| `defer_refills` | accepts | rejects | a deferred action may read what a later `defer`, which runs first, has filled again |
| `extern_move_record` | accepts | rejects | Blood passes a moved record to C by value: this closes descriptor 1. |
| `extern_unused_str` | accepts | rejects | Blood checks an extern service only when reachable code calls it. We check every one. |
| `indexed_sibling_33` | accepts | rejects | Blood returns 42. A write to another field still triggers the 32-type limit for this indexed argument. |
| `indexed_write_33` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `indexed_write_34` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `match_cover_alternatives` | accepts | rejects | the proof that a match is complete stops after 50,000 steps; 400 alternatives beside a bool need more |
| `match_cover_deep` | accepts | rejects | the proof that a match is complete names ten levels of a payload; this one asks at the twelfth |
| `match_cover_long` | accepts | rejects | the proof that a match is complete stops after 50,000 steps; 400 numbers beside a bool need more |
| `needs_twenty_one` | accepts | rejects | a `provide` with 21 layers is refused; a function may need that many services |
| `nested_ifs` | accepts | rejects | 60 nested ifs go beyond our stack; 46 fit |
| `nested_literals` | accepts | rejects | 40 nested literals of a struct with 20 fields go beyond our stack; 34 fit |
| `qualified_without_std` | accepts | rejects | Fuzz seed 7, cases 263 and 314. Both qualified names need --std here. |
| `refined_and_left` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_and_right` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_else` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_implied` | accepts | rejects | a value of a type whose rule is stricter is not taken for the wider one |
| `refined_known_local` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `slice_from_moved_array` | accepts | rejects | a slice cannot take over an array that is moved into it |
| `target_unused_package_symbol` | accepts | rejects | bdu, bpm, bbat and bterm bind C symbols supplied by their own packages. |
| `thread_join` | accepts | rejects | Blood starts and joins a thread (exit 42). This example uses a byte slot. The private job adapter requires u64 input and output. Public thread creation and joining still need runtime support. |
| `trait_default_field` | accepts | rejects | Blood checks a default body for each impl, so this one may read a field; here Self is abstract |
| `view_type_inner` | accepts | rejects | a generic body is checked once for every `T`, so a local lent beside `[T]` counts as shown by a result that holds a `[T]`, also where `T` is another type |
| `vec_without_std` | accepts | rejects | Blood supplies Vec automatically; `blood-gpu` needs `--std` to load its declaration |
| `app_extern_f64_slice` | accepts | rejects | extern service operation taking a typed slice [f64] is unsupported; blocks examples/c-library |
| `nested_catches` | accepts | rejects | 40 nested catches go beyond our stack; 28 fit |
| `branch_parameter_or_literal` | rejects | accepts | a branch gives a `str` parameter that the function only borrows, beside a literal |
| `impl_trailing_word` | rejects | accepts | Blood expects fn or } after an operation of an impl; here a stray word there is skipped |
| `budget_steps` | runs | differs | Blood stops with step_budget_exceeded here. blood-gpu accepts @budget and does not count anything. |
| `bitflags_method` | accepts | rejects | A derived BitFlags has no impl to find, so its operations cannot be called as methods. |
| `branch_mut_receiver` | accepts | rejects | Blood returns 42. The caller is not told that the callee stores a view. |
| `c_thread_perf` | accepts | rejects | a program that starts threads and reads the heap counters of `std.perf`, which are for one thread here |
| `callback_field_num` | accepts | rejects | a method of a type, named without a call, as the value of a function field |
| `callback_method_num` | accepts | rejects | a method of a type, named without a call, as the value of a generic function parameter |
| `choice_field_slice_with_owner` | accepts | rejects | a slice out of s or t while s is lent to write; t is not read later and Blood accepts it |
| `choice_record_default` | accepts | rejects | refused as unsupported: a choice between two records that hold a slice |
| `choice_record_match` | accepts | rejects | refused as unsupported: a choice between two records that hold a slice |
| `comprehension_open_type` | accepts | rejects | An untyped literal in a comprehension takes its type from a later use of the list in Blood; GPU needs it at once. |
| `dbg_site` | accepts | rejects | Blood accepts std.dbg(42u8, std.dbg_site()) (--dev prints file:line, --release strips it); GPU refuses dbg/site_here in application code. |
| `derive_hash_deep` | accepts | rejects | First refused linear nesting depth in this program for inline @derive(std.Hash): 17 structs (`@derive(std.Eq)` first refuses 33). |
| `derive_hash_option` | accepts | rejects | Option derives Hash in std. It has no impl of it here, so the record is refused. |
| `derive_hash_tree` | accepts | rejects | The derived hash of a record with a list of itself reaches a limit of the compiler. |
| `drain_record_nums` | accepts | rejects | valid, refused by the ownership check |
| `filled_deep_generic` | accepts | rejects | Vec.filled of 16 nested generic structs that own a Vec. Ten levels are accepted. |
| `filled_generic` | accepts | rejects | A program cannot hand on a copier for its own T yet. |
| `for_n_unordered_det1` | accepts | rejects | The native frame cannot supply the fields used for dispatch and cleanup. |
| `for_n_unordered_det4` | accepts | rejects | The native frame cannot supply the fields used for dispatch and cleanup. |
| `for_n_unordered_pool1` | accepts | rejects | The native frame cannot supply the fields used for dispatch and cleanup. |
| `for_n_unordered_pool4` | accepts | rejects | The native frame cannot supply the fields used for dispatch and cleanup. |
| `generic_impl_implicit_dict` | accepts | rejects | Generic function passing an implicit generic Impl dictionary that needs layout/type-id words. |
| `impl_clash_never_called` | accepts | rejects | two impls of Tag fit types in common, and the only use is in a function that nobody calls. Blood accepts it |
| `inline_closure_other_field` | accepts | rejects | a closure given to an @inline function changes another field than the one a view shows |
| `kept_view_param_arm` | accepts | rejects | valid, refused by the ownership check |
| `loop_break_mut_push` | accepts | rejects | Blood returns 42. An item that may be changed is not used after the change, and the loop is left. |
| `quote_block_place` | accepts | rejects | quote lowering refuses assignment to a local within a single-place block. |
| `simd_compound_field` | accepts | rejects | a compound assignment to a field that is a vector is refused |
| `simd_dot_compress` | accepts | rejects | @intrinsic("simd_compress") is not implemented in lower_simd.cuh |
| `size_of_enum_repr` | accepts | rejects | The size of an enum whose @repr names the type of its tag. |
| `size_of_function` | accepts | rejects | The size of a type that holds a function value. Blood says 24; using such an enum works here as well. |
| `slice_local_reassigned` | accepts | rejects | Blood lets a local slice show another list later; GPU says that the view escapes. |
| `target_dead_package_symbol` | accepts | rejects | bdu, bpm, bbat and bterm bind C symbols supplied by their own packages. |
| `target_extern_helper` | accepts | rejects | A helper is checked independently even when only a macOS arm calls it. |
| `target_extern_let_os` | accepts | rejects | The guard reads a local instead of calling target_os directly. |
| `target_extern_rhs_or` | accepts | rejects | The right side of `or` never runs when the left one holds on Linux. Only && is looked at there. |
| `thread_forwarded_param` | accepts | rejects | A forwarded callback lacks a local proof that it captures nothing. |
| `thread_move_pair` | accepts | rejects | The dedicated worker packet currently supports only u64 input and output. |
| `two_views_one_record` | accepts | rejects | two views of one record by name, the first read after the second was made. The ownership check refuses it. |
| `vec_equals_array` | accepts | rejects | Blood compares a Vec with an array of the same items; GPU wants both sides of one type. |
| `vec_item_deep_written` | accepts | rejects | A named item of a named item is written; Blood copies it, blood-gpu refuses it. |
| `vec_item_field_lent` | accepts | rejects | A field of a named item is lent as mut; Blood copies the item, blood-gpu refuses it. |
| `vec_item_field_written` | accepts | rejects | The same with a field of the item. |
| `vec_item_named_lent` | accepts | rejects | A named item is lent as mut; Blood copies it, blood-gpu refuses it. |
| `vec_item_named_pushed` | accepts | rejects | The same with push. |
| `vec_item_named_written` | accepts | rejects | `let r = g[0]` copies the item in Blood when r is written; GPU says that the view escapes. |
| `vec_item_of_item_written` | accepts | rejects | An item of an item is named and written; Blood copies it, blood-gpu refuses it. |
| `vec_item_part_written` | accepts | rejects | An item of a named item is written; Blood copies the named one, blood-gpu refuses it. |
| `vec_moved_into_slice` | accepts | rejects | Blood keeps a Vec that is moved into a local slice alive; GPU says that the view escapes. |
| `view_behind_field` | accepts | rejects | valid, refused by the ownership check |
| `view_field_swap` | accepts | rejects | two records exchange the views in their `view` fields through a local |
| `view_part_generic` | accepts | rejects | a generic record with a view of a linear value is taken apart with `let .. = move` |
| `view_part_local` | accepts | rejects | a record with a view of a linear value and a list of its own is taken apart with `let .. = move` |
| `view_part_opt_match` | accepts | rejects | an `Option` of a view of a linear value is taken out of a record and matched |
| `view_slot_gafter` | accepts | rejects | valid, refused by the ownership check |
| `view_through_wrapc_num` | accepts | rejects | valid, refused by the ownership check |
| `view_type_in_err` | accepts | rejects | valid, refused by the ownership check |
| `c_thread_alive` | runs | differs | 40 threads alive at once in 8 GiB: each of ours reserves up to 1 GiB, so pthread_create fails. |
| `callback_move_slice` | rejects | accepts | a slice given to a `move` parameter through a function value comes back as a view |
| `callback_sfirst` | rejects | accepts | a function that returns part of a str as an owned str is called through a function parameter |
| `callback_slet` | rejects | accepts | a function that returns part of a str as an owned str is called through a local function value |
| `choice_field_list_read_later` | rejects | accepts | g takes a list out of s or t while s is lent to write, and t is read later; Blood reports live_view |
| `fn_passes_itself` | rejects | accepts | a function that gives itself to a function parameter is accepted. Blood stops at link time (bad_callback). |
| `generic_item_stored` | rejects | accepts | a generic function copies an item from a slice that is given for reading only into one that may be written |
| `generic_result_trait` | rejects | accepts | can read changed data: the trait method keeps the slice in its Self, where the ownership check does not look |
| `hot_box_slice` | rejects | accepts | A box outlives the frame, so Blood refuses a slice in its value (std.Storable). That is not looked at yet. |
| `indexed_alias_param` | rejects | accepts | Blood refuses the closure because it writes through the other argument. |
| `indexed_alias_trait_param` | rejects | accepts | Blood rejects the mutable closure alias passed to the trait call. |
| `outlived_beside_after_field` | rejects | accepts | Refused by Blood. No ended memory is read: k lies in the record itself, only the view beside it shows an ended local. |
| `outlived_beside_after_write` | rejects | accepts | Refused by Blood. No ended memory is read: k lies in the record itself, only the view beside it shows an ended local. |
| `outlived_beside_before` | rejects | accepts | Only a number beside the view is read while its owner lives. Blood refuses it all the same. |
| `outlived_beside_in_block` | rejects | accepts | The owner still lives where the number is read. Blood refuses it all the same, as it cannot tell. |
| `outlived_beside_in_block_field` | rejects | accepts | The owner still lives where the number is read. Blood refuses it all the same, as it cannot tell. |
| `outlived_beside_loop` | rejects | accepts | Only a number beside the view is read while its owner lives. Blood refuses it all the same. |
| `read_slice_stored` | rejects | accepts | a slice given for reading is stored in a `mut` slice parameter. Blood refuses the assignment |
| `repr_nopad_padded` | rejects | accepts | Blood refuses @repr(C, nopad) on a struct whose C layout ends in 4 bytes of padding. |
| `simd_dot_trait_impl` | rejects | accepts | impl Trait for simd<T, N> is accepted here while Blood refuses impl target cannot be a simd vector type |
| `simd_dot_trait_impl_collide` | rejects | accepts | impl Trait for simd<T, N> is accepted here while Blood refuses impl target cannot be a simd vector type |
| `slice_mut_read_with_owner` | rejects | accepts | One expression reads a writable slice and then its list; Blood keeps the slice live to the end of it. |
| `slice_of_call_lent` | rejects | accepts | The slice of a call that only reads is lent to be written without a name; GPU accepts it. |
| `slice_of_list_or_literal` | rejects | accepts | One branch is a Vec and the other an array; Blood reports a type mismatch, GPU takes both as a slice. |
| `slice_of_literal_returned` | rejects | accepts | The slice shows a literal that ends with the function; GPU keeps it alive and accepts it. |
| `slice_of_literal_written` | rejects | accepts | Blood only shows a list literal through a local slice; GPU lets it be written. |
| `slice_stored_from_read` | rejects | accepts | take() stores the slice a, which it only reads, in c. Blood refuses the push, as c still shows x. |
| `view_of_literal` | rejects | accepts | `view [T]` takes a slice; GPU takes a list literal there too. |
| `view_of_numbers_lent_on` | rejects | accepts | a was changed while r, a view of it that went through a generic call, is still read. Blood reports live_view. |
| `view_of_range` | rejects | accepts | Blood checks this range as `view [T]` but cannot lower it; GPU runs it. |
| `view_part_close_view` | rejects | accepts | a linear value is closed through a view of it, and then once more by its owner |
| `view_through_local_name` | rejects | accepts | f gives a view of its parameter back through a local name. Blood reports view_escapes. The list belongs to main, so no freed memory is read. |

The proof that a match is complete runs only when no last arm and no simpler check closes the match. Its limit is 50,000 steps.
In a match on an enum it searches only the variants that no single arm takes whole, one after the other. The largest shape in
Blood's own compiler, 242 variants with 16 tested two levels deeper, is in `tests/many_members.py`, and so is one of 242 with 60.
Behind a tuple, an Option or a field all variants are searched, as the two gaps above show for numbers.

Std's own files cannot be given as ordinary sources: `std/asserts.blood` is refused there with `unbalanced delimiter`. With `--std` it is read (`tests/deriver_budget.py`).

With `--std`, these parts of std's runtime answer differently from Blood's build:

| Part | Difference |
|---|---|
| `with_timeout` | With either built-in Tasks provider, including through `needs`, nonpositive durations raise `std.tasks.Timeout` before the body. Positive durations run the body inline without preemption. The native pool can run a concurrent timer. |
| `all` and `race` | Both built-in providers run arms in source order at width one and join every arm. In `race` the first arm wins even if it fails. In `all` the first failure cancels the group and its error is raised after joining. Later arms still run. A native pool can finish in a different order. The tuple limit restricts `all` to 16 arms. |
| `race_ok` | At width one, arms start in source order. The first success cancels the shared token. Later arms still run and can observe cancellation. If all fail, the first arm’s error is raised after all joins. A parallel native pool may choose a different winner. |
| `scope` and `fork` | Both built-in providers run each job immediately on the calling thread. Join reads its stored result or error. An untimed wait that needs a later sibling or the parent to resume can trap with `blood trap: deadlock` (exit 101). A busy loop can still hang. |
| `std.tasks.PoolTasks` | `Tasks.width()` and `Tasks.carrier_limit()` both return 1. Native Blood chooses a width based on available CPUs and a separate limit for carrier threads. |
| `std.perf.thread_id()` in a task | The id of the calling thread, since tasks run on it. Native Blood may run a task on another thread, with another id. |
| `std.perf.heap_allocs()` | Counts each time our code takes memory from the heap. Records, tuples, text and closures live there too, which Blood keeps in registers or on the stack, so the number is usually higher than Blood's and also counts where Blood allocates nothing. `SpanDelta.allocs` takes its value from here. |
| `std.perf.heap_bytes()` | The bytes that those allocations took, with the headers of our layout and without rounding up to size classes. Memory that is released still counts, as in Blood. |
| `std.perf.buffer_copies()` | Counts the clones of a buffer. Blood also counts the copy it makes before a write to a buffer that is shared or constant. |
| `std.sys.pool_carrier_limit()` | Returns 1, since tasks run in turn on one thread. Native Blood derives it from the available CPUs. |
| `std.sys.Dns.Live` (`getaddrinfo`) | Reads `/etc/hosts` and then asks the name servers of `/etc/resolv.conf` over UDP, and over TCP when an answer is cut off. `/etc/nsswitch.conf` and `/etc/gai.conf` are not read, so there is no mDNS and no other source. Of `options` only `ndots`, `timeout`, `attempts` and `use-vc` count, and `LOCALDOMAIN` and `RES_OPTIONS` do not. Names are sent as they are, without IDN. A message with a damaged record is dropped whole, and without any other it is `DnsError.ServerFailure`, where glibc uses what lies in front of the damage or reports `NotFound`. A reply that is marked as a question, and records of a class other than IN, are ignored, where glibc accepts them. After a server's silence the other domains of the search list are not tried. `localhost` and names below it are this machine even when `/etc/hosts` does not list them. Results are sorted as in glibc, except that deprecated, home and tunnel addresses and the subnet of an IPv4 address do not count. |
| `getaddrinfo` in an `extern service` | Takes the flags `AI_PASSIVE`, `AI_NUMERICHOST` and `AI_NUMERICSERV`, and returns `EAI_BADFLAGS` for any other. Null hints count as flags 0: a family for which this machine has no address is not left out, as `AI_ADDRCONFIG` does in glibc. A service is a number. A name such as `http` returns `EAI_SERVICE`. |
| `std.sys.Host` | A program that provides it carries the code of `getaddrinfo`, 9751 bytes, also when it never resolves a name. It behaves the same. `tests/host_calls.py` names this as a known gap. |
| `std.ffi.CStr.from_str` and `from_bytes` | The C string lies in the arena, not on protected pages of its own. Using one after its `provide { std.mem.Arena }` has ended is not trapped, where Blood stops with `use_after_free`. Its memory stays until the program ends. |
| `std.tasks.parallel_for`, `par_for` and `par_for_chunks_mut` | Callbacks run in turn on the calling thread. A callback cannot depend on progress by a later callback. |
| `std.tasks.par_map` with `PoolTasks` | The callback runs on the calling thread, one item at a time. Results stay in input order as in Blood, with no parallel speedup. A callback that spins on an atomic counter waiting for a later item can hang, as in the raw-address polling in `std/sync/channel_tests.blood`. |
| `std.tasks.run_workers` with `PoolTasks` | Workers run on the calling thread in index order. A worker cannot rely on progress from a later worker. |
| Untimed waits in serial tasks | If the wait word still matches, `park_u32` reports `blood trap: deadlock` and exits 101. Timed waits retain their timeout. After a C callback address escapes, the runtime uses a private futex because a signal handler may wake it. |
| Allocation profile | `BLOOD_PROFILE_STATS_FD` and the other `BLOOD_PROFILE_*` variables have no effect: std's profiler counts its own allocator, and `blood-gpu` has another |
| Room in a string | `std.text.with_capacity` and `reserve` keep no room, so a push makes a new string. Short texts read the same; a text built from very many pushes can use up the 16 GB heap |
| Dynamic symbols | std's optional `dlopen` and `dlsym` lookups find nothing, because a program has no dynamic linker |
| C code of a package | `c_sources` are compiled and placed in the program, without libc except `memcpy`, `memmove`, `memset`, `memcmp`, `bcmp` and `strlen`, which compilers call on their own. A build refuses by name what that cannot hold: an undefined C symbol such as `malloc`, thread-local data, constructors, and `libs` (an `optional=` one is ignored). A call with more than 6 integer or 8 float arguments, and a closure given to C, are refused at the C name. `tests/c_link.py` holds these |
| std's own derives | a deriver does not run while std itself is compiled, so 8 places in std that encode or decode a type of std as JSON have no code. `std.perf.EpochLock`, the bench and the paired reports are refused where a program uses them |
| Lock diagnostics | std's own lock checker gets no hook at the exit of a thread or in a forked child |
| Many threads alive at once | Each thread reserves up to 1 GiB of address space for its heap, down to 64 MiB when that fails, so 40 threads at once do not fit in a limit of 8 GiB (`ulimit -v`) and `pthread_create` returns EAGAIN (`gaps/c_thread_alive`). Blood manages it. `pthread_join` gives back what the thread did not use. |
| Waits that nobody can end | In a program that starts no thread and gives C none of its functions, a wait without a time limit (an empty channel, a taken lock) stops with exit 101 and `blood trap: deadlock`. Blood waits forever. A program that starts a thread, or has a signal handler, waits forever here too |
| Layout hash in `std.hot` | `state_abi_lo` and `state_abi_hi` are the type id here, not Blood's `blood.hot_state_abi` hash of the layout and member names. Different types of equal layout therefore have different words, so `std/hot_tests.blood:1036` would fail. Every comparison in std also includes the type id, and nothing built here reloads, so programs behave the same. It must become a real hash before any kind of reload is supported. |
| Very large C blocks | `calloc` and `realloc` of std give 0, and `posix_memalign` ENOMEM, for more than 16 GiB, which is the most the heap can hold. Blood does so only for what the system cannot map, which depends on the machine: with 60 GiB of memory it still got 64 GiB, but not 256 GiB. A large `calloc` also takes its memory at once, since the block is cleared; glibc leaves that to the first use |
| A full heap | when a smaller block no longer fits, the program stops with `heap_exhaustion`; in Blood the same call may succeed or give 0. std's own `rt_alloc` stops at every size it cannot serve, where Blood gives 0 to a caller that then stops |

---
Reproduce: `python3 tests/parity.py` (supports `--gpu PATH`, `--suite ...`, `--llvm`, `--diff docs/parity.json`).
