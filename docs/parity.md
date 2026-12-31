# Upstream Blood Parity Dashboard (`blood-gpu` vs `.local/blood`)

- **Generated:** `2026-12-30T15:32:37Z` | **Oracle:** `blood 0.0.26 (#9278c48e, store vintage #33f2e756)`
- **Scope:** `3,708` `.blood` files (`2,874,654` LOC, `144.13` MiB) across `30` upstream packages
- **Scan time:** GPU batch `2.91s` (lock wait `0.00s`), Oracle `1.54s`, Total `20.10s`
- **Current Parity:** **1/3708** files GPU-compiled (**1** oracle-verified exact runtime match, **3521** exited early on missing `pub fn main`), **0/30** packages GPU-compiled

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

Measured on commit `752b9d7` (2026-12-31) with `--std ref/blood/std` across all 28 packages in `ref/blood/examples/` (4) and `ref/blood/apps/` (24). `examples/easyracer` and `examples/llm-gateway` sit outside `ref/blood/workspace.blood`, so Blood gets them in a temporary workspace with `pkg/**`. (The earlier 30-package total also included `std` and `compiler`; this section covers the example and application packages only.)

- **Passes `--check`:** 1 (library packages without a runnable `main`, such as `examples/c-host`)
- **Compiles:** 0
- **Runs with same exit code and output as Blood:** 0
- **Refused by Blood itself:** 0 of 28 (27 pass `blood check` and build with `--dev` and `--release`, 1 without an entry, where only `blood check` ran)

| Suite | Package | Own Files/Lines | All Files/Lines | Uses `std.tasks` | Uses `cli.Command` | Status | First Cause | First Failing Location |
|---|---|---:|---:|---|---|---|---|---|
| `apps` | `bawk2` | 37/27535 | 83/58523 | no | no | refused (1) | `arena or nesting limit` | `apps/bawk2/ir.blood:105:5` |
| `apps` | `bbat` | 23/11215 | 65/35569 | no | yes | refused (1) | `arena or nesting limit` | `pkg/walk/darwin_bulk.blood:312:9` |
| `apps` | `bbench` | 18/10079 | 29/19738 | no | yes | refused (1) | `type mismatch` | `pkg/binfmt/codesign.blood:33:40` |
| `apps` | `bcsv` | 8/6563 | 15/11265 | yes | yes | refused (1) | `syntax` | `pkg/csv/csv.blood:875:42` |
| `apps` | `bdev` | 88/50359 | 103/60938 | no | yes | refused (1) | `service or failure mismatch` | `apps/bdev/bench/bsqlite_native/run.blood:293:11` |
| `apps` | `bdiff` | 10/2338 | 25/9673 | yes | yes | refused (1) | `syntax` | `apps/bdiff/main.blood:296:122` |
| `apps` | `bdu` | 15/9423 | 59/37828 | yes | yes | refused (1) | `arena or nesting limit` | `pkg/walk/darwin_bulk.blood:312:9` |
| `apps` | `bfd` | 12/9370 | 99/63577 | yes | yes | refused (1) | `arena or nesting limit` | `pkg/walk/darwin_bulk.blood:312:9` |
| `apps` | `bfzf` | 1/1922 | 3/7212 | yes | yes | refused (1) | `syntax` | `apps/bfzf/main.blood:1910:31` |
| `apps` | `bgrep` | 43/30015 | 103/67981 | yes | yes | refused (1) | `arena or nesting limit` | `pkg/walk/darwin_bulk.blood:312:9` |
| `apps` | `bhash` | 3/1279 | 3/1279 | yes | yes | refused (1) | `syntax` | `apps/bhash/check.blood:383:31` |
| `apps` | `bjq` | 60/35471 | 106/66459 | no | yes | refused (1) | `arena or nesting limit` | `apps/bjq/query.blood:322:5` |
| `apps` | `blood-loc` | 5/4928 | 19/11906 | yes | yes | refused (1) | `arena or nesting limit` | `pkg/walk/darwin_bulk.blood:312:9` |
| `apps` | `blood-sd` | 8/3899 | 54/34887 | no | yes | refused (1) | `syntax` | `pkg/regex/pcre/search.blood:342:38` |
| `apps` | `blood-tools` | 2/1554 | 2/1554 | no | yes | refused (1) | `type mismatch` | `apps/blood-tools/main/shim_status.blood:573:45` |
| `apps` | `bmd` | 1/391 | 31/22265 | no | yes | refused (1) | `syntax` | `pkg/html/interpolator.blood:1462:27` |
| `apps` | `bpm` | 11/3838 | 77/43320 | no | yes | refused (1) | `arena or nesting limit` | `pkg/ui/tokens/rich_text.blood:83:26` |
| `apps` | `bproto` | 4/2124 | 26/14514 | no | no | refused (1) | `type mismatch` | `pkg/proto/writer/packed.blood:341:76` |
| `apps` | `bsed` | 19/9946 | 65/40934 | no | no | refused (1) | `syntax` | `apps/bsed/io.blood:1036:1` |
| `apps` | `bsort` | 19/10294 | 19/10294 | yes | no | refused (1) | `syntax` | `apps/bsort/main.blood:27:25` |
| `apps` | `bsqlite` | 1/128 | 148/115035 | no | yes | refused (1) | `syntax` | `pkg/bsqlite/functions/json1/tvf.blood:225:11` |
| `apps` | `bterm` | 14/20284 | 474/284044 | yes | no | refused (1) | `unsupported item or item limit` | `pkg/http/client/live.blood:872:1` |
| `apps` | `btoml` | 1/941 | 18/10703 | no | yes | refused (1) | `syntax` | `pkg/toml/parse/value/fast.blood:421:55` |
| `apps` | `bwc` | 5/3902 | 5/3902 | yes | yes | refused (1) | `syntax` | `apps/bwc/main.blood:525:125` |
| `examples` | `c-host` | 1/74 | 1/74 | no | no | checks, not run | — | — |
| `examples` | `c-library` | 1/40 | 1/40 | no | no | refused (1) | `unsupported item or item limit` | `examples/c-library/main.blood:6:34` |
| `examples` | `easyracer` | 16/591 | 176/101602 | yes | no | refused (1) | `unsupported item or item limit` | `pkg/http/client/live.blood:872:1` |
| `examples` | `llm-gateway` | 1/763 | 161/101774 | yes | yes | refused (1) | `unsupported item or item limit` | `pkg/http/client/live.blood:872:1` |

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

Programs in `tests/gaps/` that Blood and `blood-gpu` judge differently. `verify.py` fails when one closes, so this list stays true.

| Program | Blood | `blood-gpu` | Gap |
|---|---|---|---|
| `attribute_label` | rejects | accepts | the arguments of an attribute are not parsed, so a label that is no name is accepted. |
| `bound_unknown_namespace` | rejects | accepts | a bound that names an unbound namespace is refused by Blood; here only its last word counts |
| `copy_grows` | rejects | accepts | a type that holds a larger one of itself never ends, so it is not Copy; upstream refuses it where it is declared, we accept it |
| `copy_holds_function` | rejects | accepts | @derive(Copy) on a type that holds a closure; upstream answers invalid_copy, we accept the derive |
| `copy_holds_owner` | rejects | accepts | @derive(Copy) on a struct that holds a struct with a str; upstream answers invalid_copy, we ignore the derive and move the value |
| `copy_holds_str` | rejects | accepts | @derive(Copy) on a type that holds a str or a std.Vec; upstream answers invalid_copy, we ignore the derive and move the value |
| `copy_holds_struct` | rejects | accepts | @derive(Copy) on a struct that holds a struct without it; upstream answers invalid_copy, we ignore the derive and move the value |
| `derive_unknown` | rejects | accepts | a @derive of a name that nothing declares; blood-gpu ignores derives it does not know |
| `enum_default_range` | rejects | accepts | the default of a payload field is out of range, and nothing reads it |
| `extern_list_of_views` | rejects | accepts | deliberate extension: an extern service takes a list of borrowed byte slices ([[u8]], as std.os.Libc.writev declares); Blood calls this unsupported so far |
| `intrinsic_in_application` | rejects | accepts | Blood allows @intrinsic only in its own library; blood-gpu accepts it anywhere |
| `linear_enum_match_move` | rejects | accepts | a linear enum is matched with match move |
| `literal_zero_divisor` | rejects | accepts | Blood refuses a literal zero as divisor; here / and % compile and trap when they run |
| `loop_item_assigned` | rejects | accepts | the item of a for over a list is borrowed, so upstream refuses to assign it; we accept it, and the list stays as it was |
| `loop_item_of_temporary_named` | rejects | accepts | an element of a temporary list is moved out of the loop through a second name |
| `match_open_number` | rejects | accepts | a number is matched before its type is known. Blood needs an annotation there; here a later use decides. |
| `overflow_unknown` | rejects | accepts | @overflow takes only wrap or trap; here any word is accepted |
| `struct_default_type` | rejects | accepts | the default of a struct field has the wrong type, and nothing reads it |
| `trait_colon_alone` | rejects | accepts | a colon after the name of a trait needs a trait behind it; here it may stand alone |
| `trait_default_discard` | rejects | accepts | a trait default gives Self, which may be linear, to a type parameter that needs Discard |
| `tuple_literal_spelling` | rejects | accepts | Tuple coverage compares integer spellings, so 1 and 0x1 count as distinct patterns. |
| `write_through_struct` | rejects | accepts | writes to a slice of the caller through a struct that holds it; upstream answers cannot_mutate_immutable_borrow at the call |
| `write_through_tuple` | rejects | accepts | writes to a slice of the caller through a tuple that holds it; upstream answers cannot_mutate_immutable_borrow at the call |
| `app_bundle_item` | accepts | rejects | pub bundle declaration is unsupported; blocks bterm, easyracer and llm-gateway |
| `app_enum_17_fields` | accepts | rejects | enum variant with more than 16 payload fields hits MaxFields limit; blocks blood-loc, bbat, bdu, bfd, bgrep |
| `app_enum_65_variants` | accepts | rejects | enum with more than 64 variants hits MaxMembers limit; blocks bawk2, bjq |
| `app_extern_f64_slice` | accepts | rejects | extern service operation taking a typed slice [f64] is unsupported; blocks examples/c-library |
| `app_if_ident_quote` | accepts | rejects | identifier named `quote` before `{` in if/match header parsed as quote macro; blocks btoml, bcsv, bmd |
| `app_multi_bound_infer` | accepts | rejects | generic type inference across multiple parameterized trait bounds S: E<T> + Z<T, V>; blocks bproto |
| `app_needs_empty` | accepts | rejects | empty needs { } clause; blocks bsqlite |
| `app_needs_layer_group` | accepts | rejects | layer group name in needs { ... } clause; blocks bdev |
| `app_needs_trailing_comma` | accepts | rejects | trailing comma in needs { ... } clause; blocks bsed |
| `app_or_pattern_is_payload` | accepts | rejects | or-pattern with struct payload bindings in `is` expression; blocks blood-sd |
| `app_provide_dotted_service` | accepts | rejects | dotted service path on the left of `=` in provide { a.S = a.L }; blocks bhash, bwc, bfzf, bdiff, bsort |
| `app_struct_defaults_short_caller` | accepts | rejects | expanding struct field defaults into a short caller exhausts the caller's parsed node arena; blocks bpm |
| `app_target_macos_extern_unused` | accepts | rejects | @target(os: "macos") extern service op is refused outside std even when uncalled; affects pkg/walk/darwin_bulk.blood |
| `break_element` | accepts | rejects | break takes an element of a list out of the loop, which Blood allows |
| `break_element_loop` | accepts | rejects | break takes a text field of an indexed element out of the loop |
| `clone_generic_branching` | accepts | rejects | a branching chain of generic structs holding buf<T> is unrolled inline and hits the arena limit |
| `clone_generic_recursive` | accepts | rejects | a generic recursive type holding buf<Self> has no generated clone function |
| `const_unused_error` | accepts | rejects | Blood never looks at the type of an unused const |
| `deeper_nesting` | accepts | rejects | literals, calls and matches nested deeper than our stack allows |
| `defer_if_call` | accepts | rejects | a deferred block that ends in an `if` without `else` is refused as a type mismatch |
| `defer_refills` | accepts | rejects | a deferred action may read what a later `defer`, which runs first, has filled again |
| `extern_move_record` | accepts | rejects | Blood passes a moved record to C by value: this closes descriptor 1. |
| `extern_unused_str` | accepts | rejects | Blood checks an extern service only when reachable code calls it. We check every one. |
| `field_default_namespace` | accepts | rejects | the default of a struct field is read in the namespace of the literal, not in that of the struct |
| `indexed_sibling_33` | accepts | rejects | Blood returns 42. A write to another field still triggers the 32-type limit for this indexed argument. |
| `indexed_write_33` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `indexed_write_34` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `layer_defer` | accepts | rejects | a defer in the state of a layer is not supported |
| `layer_rest` | accepts | rejects | `..` at the end of a layer does not yet hand the missing operations to the outer layer |
| `nested_catches` | accepts | rejects | 40 nested catches go beyond our stack; 28 fit |
| `nested_literals` | accepts | rejects | 40 nested literals of a struct with 20 fields go beyond our stack; 34 fit |
| `refined_and_left` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_and_right` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_else` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_implied` | accepts | rejects | a value of a type whose rule is stricter is not taken for the wider one |
| `refined_known_local` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `slice_from_moved_array` | accepts | rejects | a slice cannot take over an array that is moved into it |
| `trait_default_field` | accepts | rejects | Blood checks a default body for each impl, so this one may read a field; here Self is abstract |
| `tuple_doubled` | accepts | rejects | a tuple that doubles six times, 64 words, goes beyond the room for the code of the function; five times fits |
| `value_4096_words` | accepts | rejects | a value of 4096 words passed directly; upstream takes it, our lowering has no room for its words |
| `inclusive_top` | runs | differs | the end of `..=` is kept as the value after it, so a loop up to the largest value of its type traps before it starts |

With `--std`, these parts of std's runtime answer differently from Blood's build:

| Part | Difference |
|---|---|
| Allocation profile | `BLOOD_PROFILE_STATS_FD` and the other `BLOOD_PROFILE_*` variables have no effect: std's profiler counts its own allocator, and `blood-gpu` has another |
| Room in a string | `std.text.with_capacity` and `reserve` keep no room, so a push makes a new string; what a program reads is the same |
| Dynamic symbols | std's optional `dlopen` and `dlsym` lookups find nothing, because a program has no dynamic linker |
| Lock diagnostics | std's own lock checker gets no hook at the exit of a thread or in a forked child |

---
Reproduce: `python3 tests/parity.py` (supports `--gpu PATH`, `--suite ...`, `--llvm`, `--diff docs/parity.json`).
