#pragma once
// Blood raw-memory, byte-order, atomic, and SSE4.1 float-rounding intrinsics (MemOp = 750).
// Covers std/rt/mem.blood, std/bytes.blood, std/bytes/ops.blood, and std/math/round.blood.
// Representation contract (aligned with x86.cuh & x86_buf.cuh):
//   - Packed byte spans (str / packed byte buffers): [u64 len, packed bytes...] -> data at ptr+8.
//   - Plain arrays/slices: [u64 len, u64 words...] -> 8-byte word slots at ptr+8 (NOT packed bytes).
//   - BufOp descriptors (buf<T> / BufSlice): {u64* data, u64 len, u64 cap} -> data ptr at [ptr+0].
//   - MemLoadU{32,64}Le / MemStoreU{16,32,64}Le operate on packed byte spans [u64 len, bytes...].
// Pass Writer by value and return n so generate/publish keep 0 GPU stack frames & 0 spills.

enum {
 MemOp = 750,
 MemAlloc = 0,         // (bytes) -> addr (8B aligned bump heap, HeapTrap)
 MemFree = 1,          // (addr) -> 0 (bump no-op)
 MemLoadU8 = 2,        // (base, off) -> u8
 MemLoadU64 = 3,       // (base, off) -> u64
 MemStoreU8 = 4,       // (base, off, val) -> 0
 MemStoreU64 = 5,      // (base, off, val) -> 0
 MemCopy = 6,          // (dst, doff, src, soff, n) -> 0
 MemMove = 7,          // (dst, doff, src, soff, n) -> 0 (overlap-safe)
 MemCmp = 8,           // (lhs, rhs, n) -> i64 (<0, 0, >0)
 MemAtomicLoadU64 = 9, // (base, off) -> u64
 MemAtomicStoreU64=10, // (base, off, val) -> 0
 MemAtomicAddI64 = 11, // (base, off, delta) -> old_val
 MemSlicePtr = 12,     // (packed_span_or_word_slice) -> u64 (ptr + 8)
 MemStrParts = 13,     // (str) -> packed 3-tuple (data_ptr, len, cap)
 MemStrFromParts = 14, // (data, len, cap) -> str
 MemLoadU32Le = 15,    // (packed_bytes_span, at) -> u32 (BoundsTrap)
 MemLoadU64Le = 16,    // (packed_bytes_span, at) -> u64 (BoundsTrap)
 MemStoreU16Le = 17,   // (packed_bytes_span, at, val) -> 0 (BoundsTrap)
 MemStoreU32Le = 18,   // (packed_bytes_span, at, val) -> 0 (BoundsTrap)
 MemStoreU64Le = 19,   // (packed_bytes_span, at, val) -> 0 (BoundsTrap)
 MemFloatRound = 20,   // (x) -> x; val: 0=f32_floor,1=f32_ceil,2=f32_trunc,4=f64_floor,5=f64_ceil,6=f64_trunc
 MemTrap = 21,         // (kind, site) -> noreturn; val = fixed Trap slot, or 0 for dynamic kind
 MemBufDataPtr = 22,   // (buf_desc {data,len,cap}) -> u64 ([buf+0], word-slot storage pointer)
 MemFence = 23,        // (order) -> 0 (mfence)
 MemGetTid = 24,       // () -> u64 (Linux x86-64 SYS_gettid = 186)
 MemStateGet = 25,     // (slot: u8) -> u64 (reads dedicated RtBss[0..255])
 MemStateSet = 26,     // (slot: u8, val: u64) -> 0 (writes dedicated RtBss[0..255])
 MemTlsAddr = 27,      // () -> u64 (dedicated RtBss+2048, 1 KiB zero-init RtTls)
 MemRootAddr = 28,     // () -> u64 (dedicated RtBss+3072, 1 KiB zero-init RtRoot)
 MemFutexWait = 29,    // (addr: u64, expected: u32) -> 0 (Linux SYS_futex FUTEX_WAIT_PRIVATE)
 MemFutexWake = 30,    // (addr: u64) -> 0; val = wake count (1 or INT32_MAX)
 MemRecordAddr = 31,   // (record_ptr) -> u64 (pins region floor, returns ptr + 8)
 MemKeep = 32,         // (word) -> 0 (pins region floor if the word may point to memory above it)
 MemSettle = 33,       // (record of two words) -> 0 (pins region floor if anything was allocated after the record)
 MemCrc32Ieee = 34,    // (crc: u32, d: [u8]) -> u32 (IEEE 802.3 CRC-32 update)
 MemSha256Blocks = 35, // (mut state: [u32], blocks: [u8]) -> 0 (FIPS 180-4 SHA-256 block compression)
 MemHeapCount = 37,    // () -> u64. val: 0 allocations, 1 buffer copies, 2 bytes, see counter.cuh
 MemClmul = 38,         // (a, b) -> u64, the low half of the product without carries
 MemAesCtrCheck = 36,  // (mut dst: [u8], rk: [u8], iv: [u8], src: [u8]) -> false (bounds-checked decline)
};
