# Upstream Blood Parity Dashboard (`blood-gpu` vs `.local/blood`)

- **Generated:** `2026-12-30T15:32:37Z` | **Oracle:** `blood 0.0.26 (#9278c48e, store vintage #33f2e756)`
- **Scope:** `3,708` `.blood` files (`2,874,654` LOC, `144.13` MiB) across `30` upstream packages
- **Scan time:** GPU batch `2.91s` (lock wait `0.00s`), Oracle `1.54s`, Total `20.10s`
- **Current Parity:** **1/3708** files GPU-compiled (**1** oracle-verified exact runtime match, **3521** exited early on missing `pub fn main`), **0/30** packages GPU-compiled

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

Measured on the sources of this revision (2027-01-01) with `--std ref/blood/std` across all 28 packages in `ref/blood/examples/` (4) and `ref/blood/apps/` (24). `examples/easyracer` and `examples/llm-gateway` sit outside `ref/blood/workspace.blood`, so Blood gets them in a temporary workspace with `pkg/**`. (The earlier 30-package total also included `std` and `compiler`; this section covers the example and application packages only.)

- **Passes `--check`:** 1 (library packages without a runnable `main`, such as `examples/c-host`)
- **Compiles:** 2 (`bsed` and `bsort`)
- **Runs with same exit code and output as Blood:** 2, in 58 test commands for `bsed` and 54 for `bsort`. The commands are not part of this repository.
- **Refused by Blood itself:** 0 of 28 (27 pass `blood check` and build with `--dev` and `--release`, 1 without an entry, where only `blood check` ran)

| Suite | Package | Own Files/Lines | All Files/Lines | Uses `std.tasks` | Uses `cli.Command` | Status | First Cause | First Failing Location |
|---|---|---:|---:|---|---|---|---|---|
| `apps` | `bawk2` | 37/27535 | 83/58523 | no | no | refused (1) | `type mismatch` | `apps/bawk2/opt/callgraph.blood:22:22` |
| `apps` | `bbat` | 23/11215 | 65/35569 | no | yes | refused (1) | `type mismatch` | `apps/bbat/cli.blood:115:17` |
| `apps` | `bbench` | 18/10079 | 29/19738 | no | yes | refused (1) | `type mismatch` | `apps/bbench/baseline.blood:103:43` |
| `apps` | `bcsv` | 8/6563 | 15/11265 | yes | yes | refused (1) | `type mismatch` | `apps/bcsv/main.blood:201:9` |
| `apps` | `bdev` | 88/50359 | 103/60938 | no | yes | refused (1) | `type mismatch` | `apps/bdev/bench/bsqlite_native/run.blood:134:13` |
| `apps` | `bdiff` | 10/2338 | 25/9673 | yes | yes | refused (1) | `type mismatch` | `apps/bdiff/options.blood:90:21` |
| `apps` | `bdu` | 15/9423 | 59/37828 | yes | yes | refused (1) | `unsupported item or item limit` | `pkg/terminal/wake.blood:55:38` |
| `apps` | `bfd` | 12/9370 | 99/63577 | yes | yes | refused (1) | `type mismatch` | `apps/bfd/main.blood:291:26` |
| `apps` | `bfzf` | 1/1922 | 3/7212 | yes | yes | refused (1) | `type mismatch` | `apps/bfzf/main.blood:86:17` |
| `apps` | `bgrep` | 43/30015 | 103/67981 | yes | yes | refused (1) | `type mismatch` | `apps/bgrep/cli/parse.blood:14:26` |
| `apps` | `bhash` | 3/1279 | 3/1279 | yes | yes | refused (1) | `type mismatch` | `apps/bhash/main.blood:157:65` |
| `apps` | `bjq` | 60/35471 | 106/66459 | no | yes | refused (1) | `type mismatch` | `apps/bjq/main.blood:229:30` |
| `apps` | `blood-loc` | 5/4928 | 19/11906 | yes | yes | refused (1) | `unknown name` | `apps/blood-loc/lang.blood:149:50` |
| `apps` | `blood-sd` | 8/3899 | 54/34887 | no | yes | refused (1) | `type mismatch` | `apps/blood-sd/main.blood:42:33` |
| `apps` | `blood-tools` | 2/1554 | 2/1554 | no | yes | refused (1) | `type mismatch` | `apps/blood-tools/main/shim_status.blood:790:29` |
| `apps` | `bmd` | 1/391 | 31/22265 | no | yes | refused (1) | `unsupported item or item limit` | `pkg/md/stream.blood:760:47` |
| `apps` | `bpm` | 11/3838 | 77/43320 | no | yes | refused (1) | `unsupported item or item limit` | `pkg/terminal/wake.blood:55:38` |
| `apps` | `bproto` | 4/2124 | 26/14514 | no | no | refused (1) | `type mismatch` | `pkg/proto/gen/lock.blood:132:65` |
| `apps` | `bsed` | 19/9946 | 65/40934 | no | no | compiles; 58 of 58 commands as Blood | — | — |
| `apps` | `bsort` | 19/10294 | 19/10294 | yes | no | compiles; 54 of 54 commands as Blood | — | — |
| `apps` | `bsqlite` | 1/128 | 148/115035 | no | yes | refused (1) | `unsupported item or item limit` | `pkg/bsqlite/query/join/guards.blood:169:28` |
| `apps` | `bterm` | 14/20284 | 474/284044 | yes | no | refused (1) | `unsupported item or item limit` | `<std>:0:0` |
| `apps` | `btoml` | 1/941 | 18/10703 | no | yes | refused (1) | `type mismatch` | `apps/btoml/main.blood:215:61` |
| `apps` | `bwc` | 5/3902 | 5/3902 | yes | yes | refused (1) | `type mismatch` | `apps/bwc/main.blood:55:26` |
| `examples` | `c-host` | 1/74 | 1/74 | no | no | checks, not run | — | — |
| `examples` | `c-library` | 1/40 | 1/40 | no | no | refused (1) | `unsupported item or item limit` | `examples/c-library/main.blood:6:34` |
| `examples` | `easyracer` | 16/591 | 176/101602 | yes | no | refused (1) | `syntax` | `examples/easyracer/src/scenario15.blood:13:17` |
| `examples` | `llm-gateway` | 1/763 | 161/101774 | yes | yes | refused (1) | `unsupported item or item limit` | `pkg/tls/ecdsa.blood:127:25` |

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
| `assigned_view_arm_outlives` | rejects | accepts | the same where the matched value ends before the view is read, a wrong accept |
| `assigned_view_arm_replaced` | rejects | accepts | the same where the matched value is replaced before the view is read, a wrong accept |
| `assigned_view_for_moved` | rejects | accepts | the same after `for s in move p`, a wrong accept |
| `assigned_view_if_moved` | rejects | accepts | the same after `if move p is ..`, which ends the name with the `if`, a wrong accept |
| `assigned_view_of_arm` | rejects | accepts | an assignment in an arm keeps a view of a name of the pattern, whose value is only borrowed. Safe while that value stays as it is |
| `assigned_view_same_block` | rejects | accepts | an assignment gives a local a view of a younger local of the same block. Safe, as nothing reads it after that one ends; Blood reports LenderKilled |
| `assigned_view_same_block_new` | rejects | accepts | the same with a new record instead of a name |
| `attribute_argument_twice` | rejects | accepts | an attribute is given the same argument twice |
| `attribute_budget_colon` | rejects | accepts | the same with `@budget(: 5)` |
| `attribute_inline_colon` | rejects | accepts | the arguments of an attribute before a function are skipped, here `@inline(: x)` |
| `attribute_twice` | rejects | accepts | a field has the same attribute twice |
| `boolean_pattern_used` | rejects | accepts | Rejecting this refutable let only in used functions needs reachability from main. |
| `branch_parameter_or_literal` | rejects | accepts | a branch gives a `str` parameter that the function only borrows, beside a literal |
| `closure_changes_argument` | rejects | accepts | a closure changes s while another argument is a field of s that can be copied: the callee sees the change, a wrong value. Blood refuses it when the callee names that parameter. |
| `closure_stores_option` | rejects | accepts | a closure stores one captured view in another captured value; upstream answers view_escapes at the closure |
| `closure_stores_tuple` | rejects | accepts | a closure stores one captured view in another captured value; upstream answers view_escapes at the closure |
| `closure_writes_through` | rejects | accepts | a closure writes to a slice of the caller through a value that holds it; upstream answers cannot_mutate_immutable_borrow |
| `copy_holds_owner` | rejects | accepts | @derive(Copy) on a struct that holds a struct with a str; upstream answers invalid_copy, we ignore the derive and move the value |
| `copy_holds_str` | rejects | accepts | @derive(Copy) on a type that holds a str or a std.Vec; upstream answers invalid_copy, we ignore the derive and move the value |
| `copy_holds_struct` | rejects | accepts | @derive(Copy) on a struct that holds a struct without it; upstream answers invalid_copy, we ignore the derive and move the value |
| `derive_clone` | rejects | accepts | Blood refuses a derived Clone ("remove Clone; non-linear types implement Clone automatically"); blood-gpu ignores it |
| `enum_default_range` | rejects | accepts | the default of a payload field is out of range, and nothing reads it |
| `extern_list_of_views` | rejects | accepts | deliberate extension: an extern service takes a list of borrowed byte slices ([[u8]], as std.os.Libc.writev declares); Blood calls this unsupported so far |
| `impl_trailing_word` | rejects | accepts | Blood expects fn or } after an operation of an impl; here a stray word there is skipped |
| `intrinsic_in_application` | rejects | accepts | Blood allows @intrinsic only in its own library; blood-gpu accepts it anywhere |
| `layer_let_const_field_path` | rejects | accepts | the let of a layer reads a field of a const that is named through its namespace, `app.sub.KP.n` |
| `lend_returned_view` | rejects | accepts | a slice that a function returned is lent to a `mut` parameter |
| `linear_derived_compare` | rejects | accepts | Blood derives nothing for a linear struct, so it refuses `==` there; here the derive works |
| `linear_enum_match_move` | rejects | accepts | a linear enum is matched with match move |
| `linear_match_argument` | rejects | accepts | A match passed to a move parameter requires an explicit move. |
| `loop_item_assigned` | rejects | accepts | the item of a for over a list is borrowed, so upstream refuses to assign it; we accept it, and the list stays as it was |
| `loop_item_of_temporary_named` | rejects | accepts | an element of a temporary list is moved out of the loop through a second name |
| `match_open_number` | rejects | accepts | a number is matched before its type is known. Blood needs an annotation there; here a later use decides. |
| `struct_default_type` | rejects | accepts | the default of a struct field has the wrong type, and nothing reads it |
| `trait_default_discard` | rejects | accepts | a trait default gives Self, which may be linear, to a type parameter that needs Discard |
| `tuple_literal_spelling` | rejects | accepts | Tuple coverage compares integer spellings, so 1 and 0x1 count as distinct patterns. |
| `unreachable_literal_arm` | rejects | accepts | an arm that repeats a literal of an earlier arm is unreachable, which Blood refuses |
| `view_copy_local` | rejects | accepts | a view of a local Copy record escapes through an option binding |
| `write_returned_view` | rejects | accepts | a slice that a function returned is written to, which Blood allows only for a `mut` binding |
| `write_through_struct` | rejects | accepts | writes to a slice of the caller through a struct that holds it; upstream answers cannot_mutate_immutable_borrow at the call |
| `write_through_tuple` | rejects | accepts | writes to a slice of the caller through a tuple that holds it; upstream answers cannot_mutate_immutable_borrow at the call |
| `app_extern_f64_slice` | accepts | rejects | extern service operation taking a typed slice [f64] is unsupported; blocks examples/c-library |
| `branch_local_or_parameter` | accepts | rejects | a branch gives a local or a str parameter that Blood copies; refused as a view that may outlive the local |
| `break_element` | accepts | rejects | break takes an element of a list out of the loop, which Blood allows |
| `clone_generic_recursive` | accepts | rejects | a generic recursive type holding buf<Self> has no generated clone function |
| `const_unused_error` | accepts | rejects | Blood never looks at the type of an unused const |
| `copy_bound_17_deep` | accepts | rejects | a Copy bound on a struct nested 17 levels deep |
| `copy_bound_17_structs` | accepts | rejects | a Copy bound on a tuple of 17 structs |
| `copy_distinct_parts` | accepts | rejects | 11 levels need more than 16,384 type slots after the retry. Blood returns 42. |
| `deeper_nesting` | accepts | rejects | literals, calls and matches nested deeper than our stack allows |
| `defer_if_call` | accepts | rejects | a deferred block that ends in an `if` without `else` is refused as a type mismatch |
| `defer_refills` | accepts | rejects | a deferred action may read what a later `defer`, which runs first, has filled again |
| `discarded_match_bare_literal` | accepts | rejects | a match in statement position with a bare literal in one arm and a call in the other |
| `empty_list_before_binding` | accepts | rejects | `if o is .Some(x) && x > 50 { [] } else { .. }`: the condition binds a name, so the empty list comes first |
| `empty_list_first_arm` | accepts | rejects | a match whose first arm is an empty list, while a later arm gives its type |
| `extern_move_record` | accepts | rejects | Blood passes a moved record to C by value: this closes descriptor 1. |
| `extern_unused_str` | accepts | rejects | Blood checks an extern service only when reachable code calls it. We check every one. |
| `indexed_sibling_33` | accepts | rejects | Blood returns 42. A write to another field still triggers the 32-type limit for this indexed argument. |
| `indexed_write_33` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `indexed_write_34` | accepts | rejects | Blood returns 42. The indexed argument can be overwritten and its Copy check exceeds 32 distinct types. |
| `match_cover_alternatives` | accepts | rejects | the proof that a match is complete stops after 50,000 steps; 400 alternatives beside a bool need more |
| `match_cover_deep` | accepts | rejects | the proof that a match is complete names ten levels of a payload; this one asks at the twelfth |
| `match_cover_long` | accepts | rejects | the proof that a match is complete stops after 50,000 steps; 400 numbers beside a bool need more |
| `move_enum_of_views_out` | accepts | rejects | a payload whose type is an enum with a view is moved out of an owned Option and matched |
| `needs_21_services` | accepts | rejects | a function that needs 21 services |
| `needs_twenty_one` | accepts | rejects | a `provide` with 21 layers is refused; a function may need that many services |
| `nested_catches` | accepts | rejects | 40 nested catches go beyond our stack; 28 fit |
| `nested_literals` | accepts | rejects | 40 nested literals of a struct with 20 fields go beyond our stack; 34 fit |
| `number_typed_by_later_use` | accepts | rejects | a number without a type indexes an array before a comparison makes it a u32 |
| `provide_name_if` | accepts | rejects | a local named `provide` before the block of an if is read as the start of a provide block |
| `qualified_without_std` | accepts | rejects | Fuzz seed 7, cases 263 and 314. Both qualified names need --std here. |
| `range_from_u32` | accepts | rejects | a range without an end whose start is a u32 |
| `range_of_u8` | accepts | rejects | a range whose start is a u8; the end is a number without a type |
| `refined_and_left` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_and_right` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_else` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `refined_implied` | accepts | rejects | a value of a type whose rule is stricter is not taken for the wider one |
| `refined_known_local` | accepts | rejects | a check in the surrounding code proves the rule of a refined type, in a form we do not follow |
| `scalar_beside_stale_view` | accepts | rejects | a number beside a view in a struct may be read after the place the view shows was changed |
| `slice_from_moved_array` | accepts | rejects | a slice cannot take over an array that is moved into it |
| `target_unused_package_symbol` | accepts | rejects | bdu, bpm, bbat and bterm bind C symbols supplied by their own packages. |
| `thread_join` | accepts | rejects | Blood starts and joins a thread (exit 42). This example uses a byte slot. The private job adapter requires u64 input and output. Public thread creation and joining still need runtime support. |
| `trait_default_field` | accepts | rejects | Blood checks a default body for each impl, so this one may read a field; here Self is abstract |
| `vec_without_std` | accepts | rejects | Blood supplies Vec automatically; `blood-gpu` needs `--std` to load its declaration |
| `view_of_tuple_result` | accepts | rejects | a name bound to the view in a tuple that a call returned, then copied with to_owned |
| `view_option_record` | accepts | rejects | wrapping a borrowed record in Option<view R> counts as moving the read parameter |
| `budget_steps` | runs | differs | Blood stops with step_budget_exceeded here. blood-gpu accepts @budget and does not count anything. |
| `inclusive_range_to_max` | runs | differs | `a[0..=n]` with n the largest u64 traps with integer_overflow; Blood traps with bounds_check |

The proof that a match is complete runs only when no last arm and no simpler check closes the match. Its limit is 50,000 steps.
In a match on an enum it searches only the variants that no single arm takes whole, one after the other. The largest shape in
Blood's own compiler, 242 variants with 16 tested two levels deeper, is in `tests/many_members.py`, and so is one of 242 with 60.
Behind a tuple, an Option or a field all variants are searched, as the two gaps above show for numbers.

With `--std`, these parts of std's runtime answer differently from Blood's build:

| Part | Difference |
|---|---|
| `with_timeout` | With either built-in Tasks provider, including through `needs`, nonpositive durations raise `std.tasks.Timeout` before the body. Positive durations run the body inline without preemption. The native pool can run a concurrent timer. |
| `race_ok` | At width one, arms start in source order. The first success cancels the shared token. Later arms still run and can observe cancellation. If all fail, the first arm’s error is raised after all joins. A parallel native pool may choose a different winner. |
| `scope` and `fork` | Both built-in providers run each job immediately on the calling thread. Join reads its stored result or error. An untimed wait that needs a later sibling or the parent to resume can trap with `blood trap: deadlock` (exit 101). A busy loop can still hang. |
| `std.tasks.PoolTasks` | `Tasks.width()` and `Tasks.carrier_limit()` both return 1. Native Blood chooses a width based on available CPUs and a separate limit for carrier threads. |
| `std.ffi.CStr.from_str` and `from_bytes` | The C string lies in the arena, not on protected pages of its own. Using one after its `provide { std.mem.Arena }` has ended is not trapped, where Blood stops with `use_after_free`. Its memory stays until the program ends. |
| `std.tasks.parallel_for`, `par_for` and `par_for_chunks_mut` | Callbacks run in turn on the calling thread. A callback cannot depend on progress by a later callback. |
| `std.tasks.par_map` with `PoolTasks` | The callback runs on the calling thread, one item at a time. Results stay in input order as in Blood, with no parallel speedup. A callback that spins on an atomic counter waiting for a later item can hang, as in the raw-address polling in `std/sync/channel_tests.blood`. |
| `std.tasks.run_workers` with `PoolTasks` | Workers run on the calling thread in index order. A worker cannot rely on progress from a later worker. |
| Untimed waits in serial tasks | If the wait word still matches, `park_u32` reports `blood trap: deadlock` and exits 101. Timed waits retain their timeout. After a C callback address escapes, the runtime uses a private futex because a signal handler may wake it. |
| Allocation profile | `BLOOD_PROFILE_STATS_FD` and the other `BLOOD_PROFILE_*` variables have no effect: std's profiler counts its own allocator, and `blood-gpu` has another |
| Room in a string | `std.text.with_capacity` and `reserve` keep no room, so a push makes a new string. Short texts read the same; a text built from very many pushes can use up the 16 GB heap |
| Dynamic symbols | std's optional `dlopen` and `dlsym` lookups find nothing, because a program has no dynamic linker |
| Lock diagnostics | std's own lock checker gets no hook at the exit of a thread or in a forked child |
| Waits that nobody can end | In a program that starts no thread and gives C none of its functions, a wait without a time limit (an empty channel, a taken lock) stops with exit 101 and `blood trap: deadlock`. Blood waits forever. A program that starts a thread, or has a signal handler, waits forever here too |
| Layout hash in `std.hot` | `state_abi_lo` and `state_abi_hi` are the type id here, not Blood's `blood.hot_state_abi` hash of the layout and member names. Different types of equal layout therefore have different words, so `std/hot_tests.blood:1036` would fail. Every comparison in std also includes the type id, and nothing built here reloads, so programs behave the same. It must become a real hash before any kind of reload is supported. |
| Very large C blocks | `calloc` and `realloc` of std give 0, and `posix_memalign` ENOMEM, for more than 16 GiB, which is the most the heap can hold. Blood does so only for what the system cannot map, which depends on the machine: with 60 GiB of memory it still got 64 GiB, but not 256 GiB. A large `calloc` also takes its memory at once, since the block is cleared; glibc leaves that to the first use |
| A full heap | when a smaller block no longer fits, the program stops with `heap_exhaustion`; in Blood the same call may succeed or give 0. std's own `rt_alloc` stops at every size it cannot serve, where Blood gives 0 to a caller that then stops |

---
Reproduce: `python3 tests/parity.py` (supports `--gpu PATH`, `--suite ...`, `--llvm`, `--diff docs/parity.json`).
