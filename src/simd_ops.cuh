#pragma once
// Blood SIMD x86-64 SSE2 opcode IDs (SimdOp = 795).
// Representation:
// - simd<bool, N>: immediate word holding bitmask in low N bits (.bitmask() is a no-op).
// - simd<T, N>: headerless (N * sizeof(T))-byte packed buffer (unaligned movdqu).
// Destination-addressed ABI for vector-producing ops:
//   top-of-stack `dst`: if dst != 0, write in-place at [dst] (0 heap alloc, r15 unchanged);
//   if dst == 0, bump-allocate nbytes on r15. All return the written vector pointer.
// Op.val encoding: nbytes | (elem_bytes << 8) | (signed_flag << 12) | (float_flag << 13) | SimdChecked
//   (when elem_bytes == 0, defaults to elem_bytes = 1 for backwards compatibility).
enum {
 SimdOp = 795,
 SimdSplat = 0,     // (x: T, dst: ptr) -> vec
 SimdLoad = 1,      // (slice: [T], at: u64, dst: ptr) -> vec (bounds-checked)
 SimdStore = 2,     // (v: vec, slice: [T], at: u64) -> unit(0) (bounds-checked)
 SimdEq = 3,        // (a: vec, b: vec) -> mask (u32/u64, 0 heap alloc)
 SimdLtU8 = 4,      // (a: vec, b: vec) -> mask (u32/u64, lane <, 0 heap alloc)
 SimdBitOr = 5,     // (a: vec, b: vec, dst: ptr) -> vec
 SimdBitXor = 6,    // (a: vec, b: vec, dst: ptr) -> vec
 SimdBitAnd = 7,    // (a: vec, b: vec, dst: ptr) -> vec
 SimdAddU8 = 8,     // (a: vec, b: vec, dst: ptr) -> vec (per-lane int add, checked under SimdChecked, or FP add)
 SimdSelect = 9,    // (mask: u32/u64, t: vec, f: vec, dst: ptr) -> vec
 SimdToArray = 10,  // (v: vec) -> [T; N] (length-prefixed word array)
 SimdFromArray = 11,// (arr: [T; N], dst: ptr) -> vec
 SimdLane = 12,     // (v: vec, idx: u64) -> T (bounds-checked)
 SimdSwizzle = 13,  // (tbl: vec, idx: vec, dst: ptr) -> vec (per-16B table lookup, >=16 -> 0)
 SimdAlignr = 14,   // (prev: vec, curr: vec, k: u32, dst: ptr) -> vec (per-16B byte shift)
 SimdWidenU8 = 15,  // (v: simd<u8, 16>, dst: ptr) -> simd<i16, 16> (zero-extend 16 u8 -> 16 i16)
 SimdShl = 16,      // (a: vec, b: vec, dst: ptr) -> vec (per-lane <<, any int width; the count is checked under SimdChecked, else masked)
 SimdShr = 17,      // (a: vec, b: vec, dst: ptr) -> vec (per-lane >>, logical/arith; count as for SimdShl)
 SimdSub = 18,      // (a: vec, b: vec, dst: ptr) -> vec (per-lane int sub, checked under SimdChecked, or FP sub)
 SimdMul = 19,      // (a: vec, b: vec, dst: ptr) -> vec (per-lane int mul, checked under SimdChecked, or FP mul)
 SimdDiv = 20,      // (a: vec, b: vec, dst: ptr) -> vec (FP div, or per-lane int div: a zero lane or MIN / -1 traps, also under @overflow(wrap))
 SimdRotl = 21,     // (v: vec, shift: u32, dst: ptr) -> vec (per-lane rol, 4/8B)
 SimdRotr = 22,     // (v: vec, shift: u32, dst: ptr) -> vec (per-lane ror, 4/8B)
 SimdSatAdd = 23,   // (a: vec, b: vec, dst: ptr) -> vec (SSE2 saturating add, 1/2B)
 SimdSatSub = 24,   // (a: vec, b: vec, dst: ptr) -> vec (SSE2 saturating sub, 1/2B)
 SimdReduceAdd = 25,// (v: vec) -> scalar T (wrapping sum of all lanes)
 SimdPopcount = 26, // (v: vec, dst: ptr) -> vec (per-lane bit count)
 SimdMadd = 27,     // (a: i16x2M, b: i16x2M, dst: ptr) -> i32xM (SSE2 pmaddwd)
 SimdSdot = 28,     // (acc: i32x4, a: i8x16, b: i8x16, dst: ptr) -> i32x4 (4x4 i8 dot+acc)
 SimdNeg = 29,      // (v: vec, dst: ptr) -> vec (IEEE sign-bit flip for f16/f32/f64, int neg, checked under SimdChecked)
 SimdFma = 30,      // (a: vec, b: vec, c: vec, dst: ptr) -> vec (f16 exact single-rounding FMA via f64)
 SimdNot = 31,      // (v: vec, dst: ptr) -> vec (bitwise NOT)
 SimdRem = 32,      // (a: vec, b: vec, dst: ptr) -> vec (per-lane remainder: int traps as SimdDiv, FP is that of fmod)
};

D constexpr U simdMeta(int nbytes,int elemBytes=1,bool sign=false,bool flt=false){
 return (U)nbytes | ((U)elemBytes<<8) | ((U)(sign?1:0)<<12) | ((U)(flt?1:0)<<13);
}
// Set for an integer + - * << >> or negation outside @overflow(wrap): a lane that overflows,
// or a shift count that is no less than the lane width, traps.
constexpr U SimdChecked=1<<14;
