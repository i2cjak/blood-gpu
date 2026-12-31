#pragma once
// Scalar IR uses one canonical word. Signed integers are sign extended,
// unsigned integers and f32 bits are zero extended. f64 uses all 64 bits.
namespace Num {
enum { U16=24, U32, I8, I16, I32, F32, F64, F16=32 };
enum { Shl=700, Shr, BitNot='~', BitAnd='&', BitOr='|', BitXor='^' };
// emit(Num::Intrinsic, operand type, operation). Arguments in source order.
// Float bitcasts require no op: unsigned words already hold the raw bits.
enum { Intrinsic=781 };
enum Operation {
 WrapAdd, WrapSub, WrapMul, WrapNeg, WrapShl, WrapShr, RotateLeft, RotateRight,
 MulHi, LeadingZeros, TrailingZeros, Popcount, SwapBytes, Abs, Sqrt,
 CarryingAdd, BorrowingSub // (lhs, rhs, bool) -> packed (word, bool)
};
}
