#pragma once
#include "types.cuh"

// Exact software IEEE-754 binary16 (f16) <-> binary32/binary64 conversions (no F16C required).
// Passes Writer by value and returns w.n (0 GPU stack frames, 0 spills).
// Contract: input in eax (F16ToF32/F32ToF16) or rax (F64ToF16); output in eax (zero-extended).
// Clobbers only rax, rcx, rdx, r10 (preserves rsi, rdi, r8, r9, r11, rbp, rsp, r15).
enum F16Conv { F16ToF32 = 0, F32ToF16 = 1, F64ToF16 = 2 };

template<class W> D __noinline__ int emitF16(W w, int kind){
 if(kind==F16ToF32){
  w.ins(0x0fb7c089c1ull);        // movzx eax, ax; mov ecx, eax
  w.ins(0x81e1);w.word(0x8000);  // and ecx, 0x8000
  w.ins(0xc1e11089c2ull);        // shl ecx, 16; mov edx, eax
  w.ins(0xc1ea0a83e21full);      // shr edx, 10; and edx, 31
  w.byte(0x25);w.word(0x3ff);    // and eax, 0x3ff
  w.ins(0x85d275);int nz=w.n;w.byte(0); // test edx, edx; jnz nz
  // exp == 0: zero or subnormal
  w.ins(0x85c074);int z=w.n;w.byte(0);  // test eax, eax; jz z
  w.ins(0x440fbdd0);             // bsr r10d, eax
  w.byte(0xba);w.word(10);       // mov edx, 10
  w.ins(0x4429d2);               // sub edx, r10d (edx = shift in 1..10)
  w.ins(0x4189ca89d1ull);        // mov r10d, ecx (sign32); mov ecx, edx
  w.ins(0xd3e0);                 // shl eax, cl
  w.byte(0x25);w.word(0x3ff);    // and eax, 0x3ff
  w.ins(0xc1e00d);               // shl eax, 13
  w.byte(0xb9);w.word(113);      // mov ecx, 113
  w.ins(0x29d1c1e117ull);        // sub ecx, edx; shl ecx, 23
  w.ins(0x09c84409d0ull);        // or eax, ecx; or eax, r10d
  w.byte(0xe9);int d1=w.n;w.word(0);
  w.put(z,w.n-z-1);
  w.ins(0x89c8);                 // mov eax, ecx (±0.0)
  w.byte(0xe9);int d2=w.n;w.word(0);
  w.put(nz,w.n-nz-1);
  w.ins(0x83fa1f74);int in=w.n;w.byte(0); // cmp edx, 31; je in
  // normal
  w.ins(0x83c270c1e217ull);      // add edx, 112; shl edx, 23
  w.ins(0xc1e00d09d009c8ull);    // shl eax, 13; or eax, edx; or eax, ecx
  w.byte(0xe9);int d3=w.n;w.word(0);
  w.put(in,w.n-in-1);
  // inf or nan
  w.ins(0xc1e00d85c07405ull);    // shl eax, 13; test eax, eax; jz +5
  w.byte(0x0d);w.word(0x400000); // or eax, 0x400000 (qNaN)
  w.byte(0x0d);w.word(0x7f800000); // or eax, 0x7f800000
  w.ins(0x09c8);                 // or eax, ecx
  w.patch(d1,w.n-d1-4);w.patch(d2,w.n-d2-4);w.patch(d3,w.n-d3-4);
  return w.n;
 }
 if(kind==F32ToF16){
  w.ins(0x4189c241c1ea10ull);    // mov r10d, eax; shr r10d, 16
  w.ins(0x4181e2);w.word(0x8000);// and r10d, 0x8000 (sign16)
  w.byte(0x25);w.word(0x7fffffff); // and eax, 0x7fffffff (abs32)
  w.byte(0x3d);w.word(0x7f800000);w.byte(0x73);int in=w.n;w.byte(0); // jae inf_nan
  w.byte(0x3d);w.word(0x47800000);w.byte(0x73);int ov=w.n;w.byte(0); // jae ovf
  w.byte(0x3d);w.word(0x38800000);w.byte(0x72);int sb=w.n;w.byte(0); // jb subnorm
  // normal RNE
  w.ins(0x89c2c1ea0d83e201ull);  // mov edx, eax; shr edx, 13; and edx, 1
  w.byte(0x2d);w.word(0x38000000); // sub eax, 0x38000000
  w.byte(0x05);w.word(0xfff);    // add eax, 0xfff
  w.ins(0x01d0c1e80d4409d0ull);  // add eax, edx; shr eax, 13; or eax, r10d
  w.byte(0xe9);int d1=w.n;w.word(0);
  w.put(sb,w.n-sb-1);
  // subnormal / underflow
  w.byte(0x3d);w.word(0x33000000);w.byte(0x72);int uf=w.n;w.byte(0); // jb underflow
  w.byte(0xb9);w.word(126);      // mov ecx, 126
  w.ins(0x89c2c1ea1729d1ull);    // mov edx, eax; shr edx, 23; sub ecx, edx (shift in 14..24)
  w.byte(0x25);w.word(0x7fffff);
  w.byte(0x0d);w.word(0x800000); // eax = mant24
  w.ins(0x89c2d3ea83e201ull);w.ins(0x01d0); // mov edx, eax; shr edx, cl; and edx, 1; add eax, edx
  w.ins(0xffc9);                 // dec ecx
  w.byte(0xba);w.word(1);
  w.ins(0xd3e2ffca01d0ffc1ull);  // shl edx, cl; dec edx; add eax, edx; inc ecx
  w.ins(0xd3e84409d0ull);        // shr eax, cl; or eax, r10d
  w.byte(0xe9);int d2=w.n;w.word(0);
  w.put(uf,w.n-uf-1);
  w.ins(0x4489d0);               // mov eax, r10d (±0)
  w.byte(0xe9);int d3=w.n;w.word(0);
  w.put(ov,w.n-ov-1);
  w.byte(0xb8);w.word(0x7c00);w.ins(0x4409d0); // ±Inf
  w.byte(0xe9);int d4=w.n;w.word(0);
  w.put(in,w.n-in-1);
  w.byte(0x3d);w.word(0x7f800000);w.byte(0x74);int ii=w.n;w.byte(0);
  w.ins(0xc1e80d);w.byte(0x25);w.word(0x3ff);
  w.byte(0x0d);w.word(0x7e00);w.ins(0x4409d0); // qNaN
  w.byte(0xe9);int d5=w.n;w.word(0);
  w.put(ii,w.n-ii-1);
  w.byte(0xb8);w.word(0x7c00);w.ins(0x4409d0); // ±Inf
  w.patch(d1,w.n-d1-4);w.patch(d2,w.n-d2-4);w.patch(d3,w.n-d3-4);
  w.patch(d4,w.n-d4-4);w.patch(d5,w.n-d5-4);
  return w.n;
 }
 // F64ToF16: exact single-rounding IEEE-754 RNE from 64-bit rax -> low 16b eax
 w.ins(0x4989c249c1ea30ull);     // mov r10, rax; shr r10, 48
 w.ins(0x4181e2);w.word(0x8000); // and r10d, 0x8000 (sign16)
 w.ins(0x48b9);w.quad(0x7fffffffffffffff);w.ins(0x4821c8); // abs64
 w.ins(0x48b9);w.quad(0x7ff0000000000000);w.ins(0x4839c8);
 w.ins(0x0f83);int in=w.n;w.word(0);
 w.ins(0x48b9);w.quad(0x40f0000000000000);w.ins(0x4839c8);
 w.ins(0x0f83);int ov=w.n;w.word(0);
 w.ins(0x48b9);w.quad(0x3f10000000000000);w.ins(0x4839c8);
 w.ins(0x0f82);int sb=w.n;w.word(0);
 // normal RNE: ((abs64 - 0x3f00000000000000) + 0x1ffffffffff + ((abs64 >> 42) & 1)) >> 42
 w.ins(0x4889c248c1ea2aull);w.ins(0x83e201); // mov rdx, rax; shr rdx, 42; and edx, 1
 w.ins(0x48b9);w.quad(0x3f00000000000000);w.ins(0x4829c8);
 w.ins(0x48b9);w.quad(0x000001ffffffffff);w.ins(0x4801c84801d0ull);
 w.ins(0x48c1e82a4409d0ull);     // shr rax, 42; or eax, r10d
 w.byte(0xe9);int d1=w.n;w.word(0);
 w.patch(sb,w.n-sb-4);
 // subnormal / underflow
 w.ins(0x48b9);w.quad(0x3e60000000000000);w.ins(0x4839c8);
 w.byte(0x72);int uf=w.n;w.byte(0);
 w.byte(0xb9);w.word(1051);      // mov ecx, 1051
 w.ins(0x4889c248c1ea34ull);w.ins(0x29d1); // mov rdx, rax; shr rdx, 52; sub ecx, edx (shift in 43..53)
 w.ins(0x48ba);w.quad(0x000fffffffffffff);w.ins(0x4821d0);
 w.ins(0x48ba);w.quad(0x0010000000000000);w.ins(0x4809d0); // rax = mant53
 w.ins(0x4889c248d3eaull);w.ins(0x83e2014801d0ull); // rdx = (rax>>cl)&1; rax += rdx
 w.ins(0xffc9);                  // dec ecx
 w.ins(0xba);w.word(1);          // mov edx, 1 (zero-extended to rdx)
 w.ins(0x48d3e248ffcaull);w.ins(0x4801d0ffc1ull); // shl rdx, cl; dec rdx; add rax, rdx; inc ecx
 w.ins(0x48d3e84409d0ull);       // shr rax, cl; or eax, r10d
 w.byte(0xe9);int d2=w.n;w.word(0);
 w.put(uf,w.n-uf-1);
 w.ins(0x4489d0);                // ±0
 w.byte(0xe9);int d3=w.n;w.word(0);
 w.patch(ov,w.n-ov-4);
 w.byte(0xb8);w.word(0x7c00);w.ins(0x4409d0); // ±Inf
 w.byte(0xe9);int d4=w.n;w.word(0);
 w.patch(in,w.n-in-4);
 w.ins(0x48b9);w.quad(0x7ff0000000000000);w.ins(0x4839c8);
 w.byte(0x74);int ii=w.n;w.byte(0);
 w.ins(0x48c1e82a);w.byte(0x25);w.word(0x3ff);
 w.byte(0x0d);w.word(0x7e00);w.ins(0x4409d0); // qNaN
 w.byte(0xe9);int d5=w.n;w.word(0);
 w.put(ii,w.n-ii-1);
 w.byte(0xb8);w.word(0x7c00);w.ins(0x4409d0); // ±Inf
 w.patch(d1,w.n-d1-4);w.patch(d2,w.n-d2-4);w.patch(d3,w.n-d3-4);
 w.patch(d4,w.n-d4-4);w.patch(d5,w.n-d5-4);
 return w.n;
}
