# Blood 0.0.26: observed rules and early front-end plan

Section 2 is the plan the front end started from. `DESIGN.md` describes what was built.

Verified empirically against `.local/blood 0.0.26 (#9278c48e)` and `ref/blood/docs/guide/{language,ownership,effects}.md`.

## 1. Critical Oracle Truths (Do Not Implement Non-Existent Syntax)

Every item below was probed directly against `.local/blood 0.0.26` (see `tests/language/parity/reject/`):

1. **No `usize` / `isize`:** Only fixed-width integers `u8`, `u16`, `u32`, `u64`, `i8`, `i16`, `i32`, `i64` and floats `f32`, `f64` exist (`unbound_name: usize`).
2. **No `T?` or `none`:** Optional values are `Option<T>` with `.Some(x)` / `Option.Some(x)` and `.None` / `Option.None` (`an optional u64 is Option<u64>`).
3. **No `use` / `import` statements:** Blood uses `namespace a.b` (active until next `namespace` or EOF) and dotted qualified paths (`foo.bar.helper()`). Never `::`.
4. **No `char` type:** Single-quoted character literals (`'A'`) are contextual integer/byte literals (valid as `u8`, `u32`, etc.; `char` is `unbound_name`).
5. **`self` is a keyword** (used in refinement `where self <= 100`), never a parameter name. Trait/method parameters use `x: Self` / `x: T`.
6. **`let` is mutable by default:** No `let mut`. `mut` appears only on parameters (`mut x: T`), call-site arguments (`f(mut x)`), and `for x in mut xs`.
7. **Test bodies** are parsed in builds. Use `blood-gpu --check INPUT.blood [...]` for package-wide type and ownership checks, including tests. This corresponds to `blood check` without a symbol argument and produces no executable.

## 2. Planned data and pass contracts

### 2.1 Deterministic Diagnostics (`src/common.cuh`)
- Replace racy `atomicCAS(&r->error, 0, code)` with a single 64-bit `atomicMin` over `((uint64_t)pos << 8) | code` (or `(pos, code)` CAS loop) so the earliest byte offset in source order always wins deterministically across all GPU threads.
- Remove mid-kernel `if (g.r->error) return;` races within a phase where threads can suppress earlier errors; check `r->error` at phase boundaries (or let all threads record their error via `atomicMin`).

### 2.2 Lexer & Tokens (`src/front.cu`, `src/literals.cuh`)
- Add tokens for: `..=` (`RangeEq`), `??` (`Coalesce`), `=>` (`FatArrow`), `+=`, `-=`, `*=`, `/=`, `%=`, `@` (`Attr`), char literals `'...'`, raw strings `r#"..."#`, hex/bin/oct int literals (`0x`, `0b`, `0o`), float literals (`1.5`, `1.5f32`, `2.5f64`), and nested string interpolation (`"${"inner ${x}"}"`).
- Keep `Token { int pos, len, k, mate; }` layout compact and O(N) GPU-parallel.

### 2.3 Parser, Types & Modules (`src/tree.cuh`, `src/symbols.cuh`)
- **AST invariants required by `src/own.cuh` and `src/lower.cuh`:**
  - `Node.next` remains the intrusive linked list for statement sequences, call arguments, match arms, and struct fields.
  - `Node.ty` is populated by `resolve` with the node's resolved type ID.
  - Parameter passing modes (`Read=0`, `Mut=1`, `Move=2`) recorded per parameter in `Decl` and per call-site arg (or resolved from callee `Decl` + explicit `move`/`mut` marker).
  - Type flags on `Decl`: `IsCopy` (`@derive(Copy)`), `IsLinear` (`linear struct`/`linear enum`), `Vis` (`Pub`/`Priv`/`Default`), `ns_id` (namespace hash/ID), `file_id` (for `priv fn T.f` file-scoping).
- **Module & Visibility rules (verified against 0.0.26):**
  - `namespace a.b` scopes declarations to `(ns_id, name)` instead of flat `name`.
  - Same-name declarations in different namespaces coexist (`alpha.val()` vs `beta.val()`).
  - `priv` items are accessible by bare name within the same namespace (across files), rejected cross-namespace.
  - `priv fn T.f` is accessible only within the same file (`file_id`).
- **Numeric type IDs:** Extend primitive enum cleanly to `Unit, Bool, U8, U16, U32, U64, I8, I16, I32, I64, F32, F64, Str, Bottom` (and `Option<T>`, tuples, `view T`, fn/closure types via compact type table or tagged IDs).

### 2.4 GPU Ownership & Loan Checker (`src/own.cuh`)
- Per-function GPU kernel running between `resolve` and `allocate` (zero CPU fallback, O(nodes) bitset dataflow per function, no quadratic scans).
- **Must enforce (all verified against 0.0.26 in `tests/language/ownfix/`):**
  1. **Copy vs Affine vs Linear:** Primitives, `Unit`, `Bool`, and `@derive(Copy)` structs/enums are Copy. Plain `struct`/`enum`/`str` are affine (moved by `move x`, struct literals `Wrap { b }`, array literals `[b]`, `match move e`). `linear struct`/`linear enum` must be consumed exactly once along every structured exit path (unless consumed by `defer`).
  2. **Use-after-move (`use_after_move`):** Moving an affine/linear local marks it moved; reading or moving again before reassignment fails. Branch join = union of moved sets; `while`/`for`/`loop` requires fixpoint / back-edge check (moving in loop without refill fails; refill before back-edge succeeds).
  3. **Partial field moves:** Moving `p.a` leaves `p.b` usable, blocks whole-struct `move p` until `p.a` is refilled.
  4. **Parameter modes:**
     - Moving out of a read param (`x: T`) → reject (`moved_read_param`).
     - Mutating a read param (`x.v = ...`) → reject (`cannot_mutate_immutable_borrow`).
     - Leaving a `mut` param moved-out at function exit → reject (`mut_place_empty`).
  5. **Call-site aliasing (`aliased_call_arguments`):** `f(mut x, mut x)` and `f(mut x, x)` reject; disjoint fields `f(mut p.a, mut p.b)` accept.
  6. **Views & Loans (`live_view`, `view_escapes`, `move_from_index`):**
     - Slicing/viewing (`let v = xs[0..2]`) borrows `xs` until `v`'s last use (NLL). Mutating `xs` while `v` is live rejects; mutating after `v`'s last use accepts.
     - Moving a non-Copy element out of an index (`move xs[0]`) rejects.
     - Returning a view of a local (`-> view [T]`) rejects.

## 3. Oracle-Verified Fixture Suites (53/53 Verified vs `.local/blood 0.0.26`)

- **`tests/language/ownfix/`** (12 accept + 18 reject = 30 fixtures):
  - **Wave 0 (ready immediately on current `blood-gpu` parser):**
    - Accept: `move_once`, `move_then_reassign`, `move_if_both_then_reassign`, `move_while_refill`, `read_borrow_twice`
    - Reject: `uam_basic`, `uam_read_after_move`, `uam_if_one_branch`, `uam_while_loop`, `uam_struct_literal`, `uam_array_literal`, `moved_read_param`
  - **Wave 1 (unlocked as `@derive(Copy)`, `mut`, `linear`, partial move, slices, `match move` land):**
    - Accept: `copy_move_twice`, `disjoint_field_mut`, `partial_move_disjoint`, `live_view_after_last_use`, `linear_consumed`, `linear_both_branches`, `linear_defer_consumed`
    - Reject: `mut_imm_param`, `mut_alias_both`, `mut_read_alias`, `mut_place_empty`, `partial_move_whole_use`, `live_view_mutation`, `move_from_index`, `view_escapes`, `match_move_uam`, `linear_leak`, `linear_half_branch`
- **`tests/language/parity/`** (12 accept + 6 reject + 5 multi-file module cases = 23 fixtures):
  - Covers numeric widths, radix/char literals, nested interpolation, tuples, `Option<T>`/`??`, `fails`/`try`/`catch`, `defer`, inline & fn-ptr closures, traits/generics, stateful `loop` & `..=`, `test` bodies (verified with `blood check`), and multi-file `namespace`/`priv` visibility.
