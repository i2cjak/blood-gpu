# Oracle Semantics Spec (`.local/blood 0.0.26`)

Verified identically on both `--dev` and `--release` (38/38 probes via `python3 tests/semantics/probe_semantics.py`).

## 1. Trap Categories (`rc=101`, `stderr` matches `blood trap: <name>`)
Authoritative `TRAPS` table in `ref/blood/compiler/bir/types.blood:771`:
- `integer_overflow` — `+`, `-`, `*` overflow on `u8/u16/u32/u64/i8/i16/i32/i64`; unary `-` on signed `MIN`; **`MIN / -1` AND `MIN % -1`** (both trap `integer_overflow`).
- `division_by_zero` — `/ 0` and `% 0` for all integer widths.
- `shift_out_of_bounds` — `<<` or `>>` when shift count `>= bit_width` or `< 0` (signed rhs). **Note:** `src/x86.cuh` needs a `ShiftTrap` slot (`blood trap: shift_out_of_bounds\n`).
- `bounds_check` — array/slice index or range out of bounds.
- `assertion_failed`, `utf8_boundary`, `requires_violation`, `ensures_violation`, `arena_out_of_memory`, `heap_budget_exceeded`.

## 2. Shifts, Bitwise & Integer Casts
- Left shift `<<` **wraps/truncates high bits** (does NOT trap on overflow): `128u8 << 1 == 0`, `64i8 << 1 == -128`.
- Signed right shift `>>` is **arithmetic** (`-16i8 >> 2 == -4`).
- Narrowing casts (`.to_u8()`, etc.) **truncate without trapping**: `0x1234u64.to_u8() == 0x34`, `(-1i64).to_u8() == 255`.
- Signed widening (`.to_i64()`, etc.) **sign-extends**: `(-5i8).to_i64() == -5`.

## 3. Floating Point (`f32` / `f64`)
- `1.0 / 0.0` produces `+Inf` (no trap).
- IEEE-754 unordered NaN comparisons: `nan == nan` is `false`, `nan != nan` is `true`, `nan < 1.0` is `false` (must handle `ucomisd`/`ucomiss` PF=1).
- Float-to-int (`.to_i64()`, `.to_u64()`) **truncates toward zero and saturates** (never traps):
  - `(-7.9).to_i64() == -7`
  - `NaN.to_i64() == 0`, `+Inf.to_i64() == I64_MAX`, `-Inf.to_i64() == I64_MIN`
  - `NaN.to_u64() == 0`, `+Inf.to_u64() == U64_MAX`, `-Inf.to_u64() == 0`

## 4. Failures (`fails`, `fail`, `?`, `??`, `catch`) & `Option<T>`
- Uncaught error propagated out of `pub fn main() -> u8 fails { E }`: exits with **`rc=1`** and writes **`blood failure: <TypeName>\n`** to `stderr` (verified for both struct `Bad` and enum `MyErr`).
- `f() ?? fallback` works on both `fails` calls and `Option<T>`.

## 5. Cleanup (`defer` / `errdefer`)
- Strictly LIFO within each scope.
- Normal exit: `defer 1; defer 2; body B` -> `B21`.
- Early `return`: inner `defer E` runs before outer `defer 2; defer 1` -> `E21`.
- `errdefer`: runs **only** on error exit, interleaved LIFO with `defer` (`defer D; errdefer E` -> normal `D`, error `ED`).
- Loop `break`/`continue`: runs current iteration's `defer`s before jumping (`for i in 0..4` with `continue` at 1, `break` at 2 -> `b012`).
- Runtime traps (`rc=101`) **skip** all `defer`/`errdefer`.

## Running
```bash
python3 tests/semantics/probe_semantics.py              # oracle --dev vs --release
python3 tests/semantics/probe_semantics.py --gpu build/blood-gpu   # diff blood-gpu vs oracle
```
