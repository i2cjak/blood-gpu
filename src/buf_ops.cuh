#pragma once
// Stack arguments follow std/vec.blood declaration order. Even mut operations
// take the buffer pointer itself, and push 0 for a unit return.
enum { BufOp=780 };
enum BufIntrinsic {
 BufNew, BufFilled, BufLen, BufGet, BufSet, BufSwap, BufPush, BufPop,
 BufTruncate, BufGrow, BufGrowU8, BufSlice, BufIntoStr,
 BufCopyWithin, BufCopySlice, BufCopyStr, BufDropFrom, BufClone
};
