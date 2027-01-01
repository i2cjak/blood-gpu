# Composite type capacity

A request gets a fresh power-of-two table, initially 4,096 slots. The library
has a separate retained table. Lookups must search the whole retained probe
chain before inserting a new key. Capping that search at 256 after removing
the insertion cap could assign two ids to the same type. Empty slots still
end a search, since entries never move or disappear during a request.

An exhausted insertion reports error 8 directly to the shared report at the
request's first byte, stage zero. This also covers speculative lowering,
quiet test bodies and library items with private error records. The byte
offset in the diagnostic is zero even after a retained library. A missing
nonzero child in substitution propagates zero up the tree. Zero itself is
legal for an empty parameter list, the end of a list or a zero array length.

Only exhaustion sets a separate flag in the shared report. An ordinary
limit at byte zero does not set it. For an application the host reruns
the same input on the GPU once with four times the request slots,
never beyond 8,388,608 slots. Each attempt clears the report,
request slots and Copy marks. The next request starts with its own normal
size. A retained library keeps its original type capacity. If the larger table fits, a
competing diagnostic can now surface instead of the capacity error.

For the binary Copy tree in `tests/full_table.py`, ten levels fit after
one retry. Eleven levels exceed 16,384 slots. Both reference modes accept
that case, recorded in `tests/gaps/accept/copy_distinct_parts.blood`.

The host handles parser, lowering, ownership and type exhaustion in one loop. It reads both
signals from the existing final report. Only a body shortage needs a
second download for the allocation size. Each body can grow by eight
twice, within a shared 128 MiB growth budget. A larger type table survives
body retries, and per-body sizes survive a type retry. Parser nodes, operations and names grow
together for each affected body. A parser shortage stops the pipeline
before resolve can read an incomplete tree. The ownership pass keeps its items and frames behind the
operations, so a shortage there grows the same arrays. The next request resets both limits.

## Caller audit

These are source lines before the change. The table describes the effect of
an unreported zero by inspection. A later check may still refuse the program.
“Accept” means that the compiler can continue despite losing a type or check.
“Value” identifies code paths where the lost information can also affect
instructions. It does not mean that a wrong executable has been observed at
every site.

| File under src | Lines | Behavior with the old probe limit |
| --- | --- | --- |
| types.cuh | array, slice, subst | Array and slice pass zero back. Substitution could intern a parent with a missing child, including a truncated list (accept). |
| tree.cuh | 296, 688 | made explicitly refuses with 8. An unchecked failure list can truncate to empty, losing a declared failure (accept), or reject its use later. |
| traits.cuh | 9, 123–124 | boundType propagates zero. Signature builders at 64 and 80 refuse with 8. Comparing substitutions to valid operation types rejects with 4. Other dictionary uses are below. |
| lower.cuh | 183, 188–190, 221 | An applied list can appear absent or short. Argument list creation at 188 refuses with 4. Option, Result, instance and field types propagate zero, accepted without a required type or refused against a concrete one. |
| lower.cuh | 234, 277 | A coerced temporary can bind with type zero. A missing field type bypasses the recursive ownership copy (value, aliasing). |
| lower.cuh | 472, 646, 1557 | Fresh byte arrays, option expressions and generic call results propagate zero. A concrete expected type rejects, an unused result can pass. |
| lower.cuh | 963, 977, 1037, 1045 | Pattern fields lose type information. A missing argument expectation disables contextual checking or conversion (accept or value). A missing closure list can cause an arity rejection. |
| lower.cuh | 1123, 1274, 1729 | An absent slice skips conversion (value). Both explicit array builders check zero and reject with 4. |
| lower.cuh | 1652, 1664 | Base record fields skip ownership copying on zero (value). |
| lower.cuh | 1676–1677, 1836–1837 | Tuple or function list can truncate. Inference can accept a discarded result, explicit function expectations reject a mismatched id. |
| lower_buf.cuh | 34, 70 | Zero selects ordinary growth. A missing composite element bypasses filled-buffer separation (value). A simple scalar substitution needs no insertion. |
| lower_clone.cuh | 20, 47, 81 | A non-nominal zero can make clone analysis refuse the type or skip requesting a helper. |
| lower_clone.cuh | 160, 171, 176 | A zero field or payload can skip a necessary deep clone (value). |
| lower_extern.cuh | 74, 96, 110, 119 | Missing field layout returns -1 and rejects. The lookahead ends a field run, then the field is checked. A zero bare field fails the integer handle test. |
| lower_fail.cuh | 18, 20, 168, 188, 216 | A handler or inferred error list, result type, remaining row or catch binding may disappear (accept). A required single-error row rejects if empty. |
| lower_generic_fail.cuh | 12 | Explicit refusal with 8. |
| lower_intrinsic.cuh | 24, 99 | Missing type can skip separation (value) or take the ordinary field path instead of a narrow load. Scalar types themselves require no interning. |
| lower_intrinsic.cuh | 34, 42, 50, 87, 108, 206 | Scalar, layout or pointer checks refuse zero. Independently recognized library wrappers do not use the substituted type for their emission. |
| lower_numeric.cuh | 36–38 | Checked tuple construction refuses on any missing part. |
| lower_quote.cuh | 67, 131 | Synthetic buffers bind unchecked (accept). |
| lower_simd.cuh | 91, 194 | Select rejects against a valid mask signature. Comparison results propagate zero and may pass if discarded. |
| lower_str.cuh, lower_sys.cuh | 24 and 37, 43 | A zero raised row erases failure information (accept). The option in lower_sys.cuh at 7 is checked. |
| lower_trait.cuh | 6, 144–145, 191, 226 | Missing argument lists or results can look absent (accept). A zero dictionary key can match another missing key in held. Otherwise a missing bound cannot select its intended impl and can reject. |
| lower_trait.cuh | 34, 98, 238, 265, 309 | Unordered, ordering and equality reject unknown types, including after projection. A nonempty expected parameter list mismatches zero. |
| lower_vec.cuh | 19 | A converted slice returns zero, which a required type rejects but an inferred temporary can accept. |
| own.cuh | all | Reads type ids and follows existing links. No direct insertion or substitution. |

## Reproductions

With 4,096 array lengths chosen to occupy distinct home slots, the old
compiler accepted both a discarded tuple and a tuple bound to an unused local.
Reading the second field instead produced a type mismatch at byte 54526.
An array literal needing a fresh entry produced a type mismatch at byte 54513.
With consecutive lengths starting at 12000, even 4,094 entries were refused
at byte 898.

A generic record also showed a silent wrong value. The copy test fills
4,091 home slots with arrays and the other five with generic types. Copying
`Outer<u8>` requires a sixth type, `Inner<u8>`. The old compiler lost that
type and skipped copying the inner record. Setting the copy's field to 7
changed the original from 42 to 7 in 50 of 50 runs. Both reference modes
returned 42. Removing one filler restored 42 in all 50 runs.

Run `python3 tests/full_table.py` from the project root. It checks exact-fit,
overflow, recovery, a competing diagnostic, a tuple introduced in lowering,
and a retained collision chain across the wrap point. It compares whole
executables on success and checks status, text, position and absence of an
output file on failure.

## Lookup cost on rich-1024

Each value is the median ratio to the compiler at 1717b02 over balanced
pairs. Each group used its own session. The first three variants used
eight pairs each. The remaining comparisons used sixteen.

| Session | Change | Resolve | Device total |
| --- | --- | ---: | ---: |
| 1 | f1, larger Types object | 0.987 | 0.980 |
| 1 | f2, table header and separate slow path | 0.982 | 0.976 |
| 1 | f3, table header and inline full scan | 1.009 | 1.006 |
| 2 | Baseline against itself | 0.999 | 1.005 |
| 2 | Only propagate missing children in subst | 1.000 | 1.004 |
| 2 | c1, cache lookup metadata | 1.022 | 1.011 |
| 3 | Baseline against itself | 0.998 | 0.997 |
| 3 | f3 repeated | 1.022 | 1.012 |
| 3 | c2, stop all workers on exhaustion | 1.026 | 1.023 |

We kept f3. In resolve, c2 reduced the frame for Types::make from 24
bytes to 16 without improving time. The isolated subst checks showed
no measurable cost. The cause of the roughly 2% increase in resolve
time remains unknown.
