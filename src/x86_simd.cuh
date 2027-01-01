#pragma once
#include "simd_ops.cuh"

// Resolve destination pointer in r8: if r8 == 0, bump-allocate nbytes on r15 into r8.
// Preserves rax, rcx, rdx, rsi, rdi, r9, r10. Leaves final dst pointer in r8 and pushed on stack.
template<class W> D __forceinline__ void simdResolveDst(W&w,int nbytes){
 int alloc=nbytes<8?8:nbytes;
 w.ins(0x4d85c0);               // test r8, r8
 w.byte(0x75);int have=w.n;w.byte(0); // jnz have
 w.ins(0x4d89f8);               // mov r8, r15
 w.ins(0x4983c7);w.byte(alloc); // add r15, alloc
 w.bump();
 w.put(have,w.n-have-1);
 w.ins(0x4150);                 // push r8 (result ptr)
}

template<class W> D __forceinline__ void simdLoadElem(W&w,int eb,bool sign){
 if(eb==1)w.ins(sign?0x480fbe06:0x0fb606);      // movsx/movzx [rsi]
 else if(eb==2)w.ins(sign?0x480fbf06:0x0fb706);
 else if(eb==4)w.ins(sign?0x486306:0x8b06);
 else w.ins(0x488b06);                          // mov rax, [rsi]
}

template<class W> D __forceinline__ void simdStoreElem(W&w,int eb){
 if(eb==1)w.ins(0x8807);        // mov [rdi], al
 else if(eb==2)w.ins(0x668907); // mov [rdi], ax
 else if(eb==4)w.ins(0x8907);   // mov [rdi], eax
 else w.ins(0x488907);          // mov [rdi], rax
}

// Trap unless rax, the exact result for one lane, fits the lane. Clobbers r9.
template<class W> D __forceinline__ void simdFits(W&w,int eb,bool sign){
 if(eb==8)return;
 w.ins(eb==1?(sign?0x4c0fbec8:0x440fb6c8):eb==2?(sign?0x4c0fbfc8:0x440fb7c8):(sign?0x4c63c8:0x4189c1)); // r9 = the lane read back
 w.ins(0x4939c1);w.require(0x74);  // cmp r9, rax
}

// Baseline SSE2 x86-64 codegen for simd<T, N> (nbytes=8|16|32|64, elem=1|2|4|8B)
// and immediate-mask simd<bool, N>. Passes Writer by value (0 GPU stack frames, 0 spills).
template<class W> D __noinline__ int emitSimd(W w,int kind,U meta){
 int nbytes=(int)(meta&0xff);
 int eb=(int)((meta>>8)&0xf);if(!eb)eb=1;
 bool sign=((meta>>12)&1)!=0;
 bool flt=((meta>>13)&1)!=0,checked=(meta&SimdChecked)!=0;
 if(nbytes!=2&&nbytes!=4&&nbytes!=8&&nbytes!=16&&nbytes!=32&&nbytes!=64)nbytes=16;
 int lanes=nbytes/eb;
 switch(kind){
 case SimdSplat:{
  w.ins(0x4158);                 // pop r8 (dst)
  w.byte(0x58);                  // pop rax (scalar elem)
  simdResolveDst(w,nbytes);
  if(eb==1&&nbytes>=16){
   w.ins(0x0fb6c0);
   w.ins(0x69c0);w.word(0x01010101u);
   w.ins(0x660f6ec0);
   w.ins(0x660f70c000);
   for(int off=0;off<nbytes;off+=16){
    if(!off)w.ins(0xf3410f7f00);
    else{w.ins(0xf3410f7f40);w.byte(off);}
   }
  }else{
   w.ins(0x4c89c7);
   w.byte(0xb9);w.word(lanes);
   int loop=w.n;
   simdStoreElem(w,eb);
   w.ins(0x4883c7);w.byte(eb);
   w.ins(0xffc9);
   w.byte(0x75);w.byte(loop-w.n-1);
  }
  break;}

 case SimdLoad:{
  w.ins(0x4158);                 // pop r8 (dst)
  w.ins(0x595e);                 // pop rcx (at), pop rsi (slice)
  w.ins(0x488d41);w.byte(lanes); // lea rax, [rcx + lanes]
  w.ins(0x4839c8);w.require(0x73,BoundsTrap);
  w.ins(0x483b4608);w.require(0x76,BoundsTrap);
  w.ins(0x488b36);               // mov rsi, [rsi]
  w.ins(0x488d34ce);             // lea rsi, [rsi + rcx*8]
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);
  w.byte(0xb9);w.word(lanes);
  int loop=w.n;
  w.ins(0x488b06);               // mov rax, [rsi]
  simdStoreElem(w,eb);
  w.ins(0x4883c608);
  w.ins(0x4883c7);w.byte(eb);
  w.ins(0xffc9);
  w.byte(0x75);w.byte(loop-w.n-1);
  break;}

 case SimdStore:{
  w.ins(0x595f5e);               // pop rcx (at), pop rdi (slice), pop rsi (v)
  w.ins(0x488d41);w.byte(lanes);
  w.ins(0x4839c8);w.require(0x73,BoundsTrap);
  w.ins(0x483b4708);w.require(0x76,BoundsTrap);
  w.ins(0x488b3f);
  w.ins(0x488d3ccf);
  w.byte(0xb9);w.word(lanes);
  int loop=w.n;
  simdLoadElem(w,eb,sign);
  w.ins(0x488907);
  w.ins(0x4883c6);w.byte(eb);
  w.ins(0x4883c708);
  w.ins(0xffc9);
  w.byte(0x75);w.byte(loop-w.n-1);
  w.ins(0x6a00);
  break;}

 case SimdEq:{
  w.ins(0x5f5e);                 // pop rdi (b), pop rsi (a)
  if(!flt&&eb==1&&(nbytes==16||nbytes==32)){
   w.ins(0xf30f6f06);w.ins(0xf30f6f0f);
   w.ins(0x660f74c1);w.ins(0x660fd7c0);
   if(nbytes==32){
    w.ins(0xf30f6f4610);w.ins(0xf30f6f4f10);
    w.ins(0x660f74c1);w.ins(0x660fd7d0);
    w.ins(0xc1e210);w.ins(0x09d0);
   }
  }else if(flt&&eb==2){
   w.ins(0x4531c04531c9ull);     // xor r8d, r8d; xor r9d, r9d
   int loop=w.n;
   w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec0); // movd xmm0, eax
   w.ins(0x0fb707);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec8); // movd xmm1, eax
   w.ins(0x0f2ec1);              // ucomiss xmm0, xmm1
   w.byte(0x7a);w.byte(6);w.byte(0x75);w.byte(4);
   w.ins(0x4d0fabc8);            // bts r8, r9
   w.ins(0x4883c6024883c702ull);
   w.ins(0x49ffc14983f9);w.byte(lanes);
   w.ins(0x0f82);w.word(loop-(w.n+4));
   w.ins(0x4c89c0);
  }else if(flt){
   w.ins(0x4531c0);              // xor r8d, r8d
   w.ins(0x31c9);                // xor ecx, ecx
   int loop=w.n;
   if(eb==4){w.ins(0xf30f1006);w.ins(0xf30f100f);w.ins(0x0f2ec1);} // movss; ucomiss xmm0,xmm1
   else{w.ins(0xf20f1006);w.ins(0xf20f100f);w.ins(0x660f2ec1);}    // movsd; ucomisd xmm0,xmm1
   w.byte(0x7a);w.byte(6);       // jp skip (NaN != NaN)
   w.byte(0x75);w.byte(4);       // jne skip
   w.ins(0x490fabc8);            // bts r8, rcx
   w.ins(0x4883c6);w.byte(eb);
   w.ins(0x4883c7);w.byte(eb);
   w.ins(0x48ffc1);
   w.ins(0x4883f9);w.byte(lanes);
   w.byte(0x72);w.byte(loop-w.n-1);
   w.ins(0x4c89c0);
  }else{
   w.ins(0x4531c0);w.ins(0x31c9);
   int loop=w.n;
   simdLoadElem(w,eb,false);
   w.ins(0x4889f2);w.ins(0x4889fe);w.ins(0x4989c1);
   simdLoadElem(w,eb,false);
   w.ins(0x4889d6);w.ins(0x4c39c8);
   w.byte(0x75);w.byte(4);
   w.ins(0x490fabc8);
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(lanes);
   w.byte(0x72);w.byte(loop-w.n-1);
   w.ins(0x4c89c0);
  }
  w.byte(0x50);break;}

 case SimdLtU8:{
  w.ins(0x5f5e);                 // pop rdi (b), pop rsi (a)
  if(!flt&&eb==1&&(nbytes==16||nbytes==32)){
   if(!sign){
    w.byte(0xb8);w.word(0x80808080u);
    w.ins(0x660f6ed0);w.ins(0x660f70d200);
   }
   w.ins(0xf30f6f06);w.ins(0xf30f6f0f);
   if(!sign){w.ins(0x660fefc2);w.ins(0x660fefca);}
   w.ins(0x660f64c8);w.ins(0x660fd7c1);
   if(nbytes==32){
    w.ins(0xf30f6f4610);w.ins(0xf30f6f4f10);
    if(!sign){w.ins(0x660fefc2);w.ins(0x660fefca);}
    w.ins(0x660f64c8);w.ins(0x660fd7d1);
    w.ins(0xc1e210);w.ins(0x09d0);
   }
  }else if(flt&&eb==2){
   w.ins(0x4531c04531c9ull);     // xor r8d, r8d; xor r9d, r9d
   int loop=w.n;
   w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec0);
   w.ins(0x0fb707);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec8);
   w.ins(0x0f2ec8);              // ucomiss xmm1, xmm0 (b > a)
   w.byte(0x76);w.byte(4);
   w.ins(0x4d0fabc8);            // bts r8, r9
   w.ins(0x4883c6024883c702ull);
   w.ins(0x49ffc14983f9);w.byte(lanes);
   w.ins(0x0f82);w.word(loop-(w.n+4));
   w.ins(0x4c89c0);
  }else if(flt){
   w.ins(0x4531c0);w.ins(0x31c9);
   int loop=w.n;
   if(eb==4){w.ins(0xf30f1006);w.ins(0xf30f100f);w.ins(0x0f2ec8);} // ucomiss xmm1, xmm0 (b > a)
   else{w.ins(0xf20f1006);w.ins(0xf20f100f);w.ins(0x660f2ec8);}
   w.byte(0x76);w.byte(4);       // jbe skip (covers NaN too since CF=1/ZF=1)
   w.ins(0x490fabc8);            // bts r8, rcx
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(lanes);
   w.byte(0x72);w.byte(loop-w.n-1);
   w.ins(0x4c89c0);
  }else{
   w.ins(0x4531c0);w.ins(0x31c9);
   int loop=w.n;
   simdLoadElem(w,eb,sign);
   w.ins(0x4889f2);w.ins(0x4889fe);w.ins(0x4989c1);
   simdLoadElem(w,eb,sign);
   w.ins(0x4889d6);w.ins(0x4939c1); // cmp r9, rax
   w.byte(sign?0x7d:0x73);w.byte(4);
   w.ins(0x490fabc8);
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(lanes);
   w.byte(0x72);w.byte(loop-w.n-1);
   w.ins(0x4c89c0);
  }
  w.byte(0x50);break;}

 case SimdBitOr:
 case SimdBitXor:
 case SimdBitAnd:
 case SimdAddU8:
 case SimdSub:
 case SimdMul:
 case SimdDiv:
 case SimdRem:
 case SimdSatAdd:
 case SimdSatSub:{
  if(flt&&(kind==SimdAddU8||kind==SimdSub||kind==SimdMul||kind==SimdDiv)){
   unsigned fpOp=kind==SimdAddU8?0x58:kind==SimdSub?0x5c:kind==SimdMul?0x59:0x5e;
   if(eb==2){
    w.ins(0x4158415b5eull);      // pop r8 (dst), pop r11 (b), pop rsi (a)
    simdResolveDst(w,nbytes);
    w.ins(0x4c89c7);             // mov rdi, r8
    w.ins(0x41b9);w.word(lanes); // mov r9d, lanes
    int loop=w.n;
    w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec0);
    w.ins(0x410fb703);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec8);
    w.ins(0xf30f);w.byte(fpOp);w.byte(0xc1);
    w.ins(0x660f7ec0);w.n=emitF16(w,F32ToF16);w.ins(0x668907);
    w.ins(0x4883c6024983c302ull);w.ins(0x4883c702);
    w.ins(0x41ffc9);w.ins(0x0f85);w.word(loop-(w.n+4));
    break;
   }
   w.ins(0x4158);                // pop r8 (dst)
   w.ins(0x5a5e);                // pop rdx (b), pop rsi (a)
   simdResolveDst(w,nbytes);
   w.ins(0x4c89c7);              // mov rdi, r8
   w.byte(0xb9);w.word(lanes);
   int loop=w.n;
   if(eb==4){
    w.ins(0xf30f1006);w.ins(0xf30f100a); // movss xmm0,[rsi]; movss xmm1,[rdx]
    w.ins(0xf30f);w.byte(fpOp);w.byte(0xc1);
    w.ins(0xf30f1107);           // movss [rdi], xmm0
   }else{
    w.ins(0xf20f1006);w.ins(0xf20f100a);
    w.ins(0xf20f);w.byte(fpOp);w.byte(0xc1);
    w.ins(0xf20f1107);
   }
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c2);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
   break;
  }
  if(flt&&kind==SimdRem){
   // fprem is exact, see floating() in x86_numeric.cuh. st0 = lane of a, st1 = lane of b.
   w.ins(0x4158);w.ins(0x5a5e);  // pop r8(dst), rdx(b), rsi(a)
   simdResolveDst(w,nbytes);
   w.ins(0x4c89c7);              // mov rdi, r8
   if(eb==2)w.ins(0x4989d3);     // mov r11, rdx: emitF16 leaves r9 and r11 alone
   w.ins(0x41b9);w.word(lanes);  // mov r9d, lanes
   int loop=w.n,size=eb==8?0xdd:0xd9;
   if(eb==2){
    w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.byte(0x50);   // push a
    w.ins(0x410fb703);w.n=emitF16(w,F16ToF32);w.byte(0x50); // push b
    w.ins(0xd90424);w.ins(0xd9442408);                      // fld dword [rsp]; fld dword [rsp+8]
   }else{w.byte(size);w.byte(0x02);w.byte(size);w.byte(0x06);} // fld [rdx]; fld [rsi]
   w.ins(0xd9f8dfe0);w.ins(0xf6c40475f7ddd9);               // again: fprem; fnstsw ax; test ah, 4; jnz again; fstp st1
   if(eb==2){w.ins(0xd95c2408);w.ins(0x5858);w.n=emitF16(w,F32ToF16);w.ins(0x668907);} // fstp dword [rsp+8]; pop rax twice; mov [rdi], ax
   else{w.byte(size);w.byte(0x1f);}                         // fstp [rdi]
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(eb==2?0x4983c3:0x4883c2);w.byte(eb);
   w.ins(0x41ffc9);w.ins(0x0f85);w.word(loop-(w.n+4));
   break;
  }
  if(kind==SimdMul){
   w.ins(0x4158);w.ins(0x5a5e);  // pop r8(dst), rdx(b), rsi(a)
   simdResolveDst(w,nbytes);
   w.ins(0x4c89c7);w.byte(0xb9);w.word(lanes);
   int loop=w.n;
   simdLoadElem(w,eb,sign);
   w.ins(0x4989c1);              // mov r9, rax
   w.ins(0x4989f2);w.ins(0x4889d6); // save rsi in r10, rsi = rdx
   simdLoadElem(w,eb,sign);
   w.ins(0x4c89d6);              // restore rsi
   if(checked&&eb==8&&!sign){w.ins(0x4989d3);w.ins(0x49f7e1);w.ins(0x4c89da);} // mul r9, with rdx kept in r11
   else w.ins(0x490fafc1);       // imul rax, r9
   if(checked){if(eb==8)w.require(0x71);simdFits(w,eb,sign);}
   simdStoreElem(w,eb);
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c2);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
   break;
  }
  if(kind==SimdDiv||kind==SimdRem){
   w.ins(0x4158);w.ins(0x5a5e);  // pop r8(dst), rdx(b), rsi(a)
   simdResolveDst(w,nbytes);
   w.ins(0x4c89c7);w.byte(0xb9);w.word(lanes);
   // A zero in any lane comes before an overflow in another one.
   int zero=w.n;
   w.ins(eb==1?0x807c0aff:eb==2?0x66837c4afe:eb==4?0x837c8afc:0x48837ccaf8);w.byte(0); // cmp lane rcx-1 of b, 0
   w.require(0x75,DivideTrap);
   w.ins(0xffc9);w.byte(0x75);w.byte(zero-w.n-1);
   w.ins(0x4989d2);w.ins(0x41bb);w.word(lanes); // mov r10, rdx; mov r11d, lanes
   int loop=w.n;
   simdLoadElem(w,eb,sign);
   w.ins(eb==1?(sign?0x490fbe0a:0x410fb60a):eb==2?(sign?0x490fbf0a:0x410fb70a):eb==4?(sign?0x49630a:0x418b0a):0x498b0a); // rcx = [r10]
   if(sign){
    if(eb==8){                   // MIN / -1 faults in idiv
     w.ins(0x4883f9ff);w.byte(0x75);int skip=w.n;w.byte(0);
     w.ins(0x4989c1);w.ins(0x49f7d9);w.require(0x71);
     w.put(skip,w.n-skip-1);
    }
    w.ins(0x4899);w.ins(0x48f7f9); // cqo; idiv rcx
    simdFits(w,eb,true);
   }else{w.ins(0x31d2);w.ins(eb==8?0x48f7f1:0xf7f1);}
   if(kind==SimdRem)w.ins(0x4889d0);
   simdStoreElem(w,eb);
   w.ins(0x4883c6);w.byte(eb);w.ins(0x4983c2);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
   w.ins(0x41ffcb);w.byte(0x75);w.byte(loop-w.n-1);
   break;
  }
  unsigned op=0;
  if(kind==SimdBitOr)op=0x660febc1u;
  else if(kind==SimdBitXor)op=0x660fefc1u;
  else if(kind==SimdBitAnd)op=0x660fdbc1u;
  else if(kind==SimdAddU8)op=eb==1?0x660ffcc1u:eb==2?0x660ffdc1u:eb==4?0x660ffec1u:0x660fd4c1u;
  else if(kind==SimdSub)op=eb==1?0x660ff8c1u:eb==2?0x660ff9c1u:eb==4?0x660ffac1u:0x660ffbc1u;
  else if(kind==SimdSatAdd)op=eb==1?(sign?0x660fecc1u:0x660fdcc1u):(sign?0x660fedc1u:0x660fddc1u);
  else if(kind==SimdSatSub)op=eb==1?(sign?0x660fe8c1u:0x660fd8c1u):(sign?0x660fe9c1u:0x660fd9c1u);
  w.ins(0x4158);                 // pop r8 (dst)
  w.ins(0x5f5e);                 // pop rdi (b), pop rsi (a)
  simdResolveDst(w,nbytes);
  checked&=kind==SimdAddU8||kind==SimdSub;
  if(checked)w.ins(0x660fefe4);  // pxor xmm4, xmm4: the top bit of every lane that overflowed
  for(int off=0;off<nbytes;off+=16){
   if(!off){w.ins(0xf30f6f06);w.ins(0xf30f6f0f);}
   else{
    w.ins(0xf30f6f46);w.byte(off);
    w.ins(0xf30f6f4f);w.byte(off);
   }
   if(checked)w.ins(0x660f6fd0); // movdqa xmm2, xmm0 (a)
   w.ins(op);                    // xmm0 = r
   if(checked){
    if(sign){                    // + : (a^r)&(b^r)   - : (a^r)&(a^b)
     if(kind==SimdSub)w.ins(0x660fefca);  // pxor xmm1, xmm2
     w.ins(0x660fefd0);                   // pxor xmm2, xmm0
     if(kind==SimdAddU8)w.ins(0x660fefc8);// pxor xmm1, xmm0
     w.ins(0x660fdbd1);                   // pand xmm2, xmm1
    }else if(kind==SimdAddU8){   // carry of a+b=r: (a&b)|((a|b)&~r)
     w.ins(0x660f6fda);w.ins(0x660fdbd9); // xmm3 = a & b
     w.ins(0x660febca);w.ins(0x660f6fd0); // xmm1 |= a; xmm2 = r
     w.ins(0x660fdfd1);w.ins(0x660febd3); // xmm2 = ~xmm2 & xmm1 | xmm3
    }else{                       // borrow of a-b=r, the carry of r+b=a: (r&b)|((r|b)&~a)
     w.ins(0x660f6fd8);w.ins(0x660fdbd9); // xmm3 = r & b
     w.ins(0x660febc8);                   // xmm1 |= r
     w.ins(0x660fdfd1);w.ins(0x660febd3); // xmm2 = ~a & xmm1 | xmm3
    }
    w.ins(0x660febe2);           // por xmm4, xmm2
   }
   if(!off)w.ins(0xf3410f7f00);else{w.ins(0xf3410f7f40);w.byte(off);}
  }
  if(checked){                   // a vector below 16 bytes ignores what was loaded behind it
   unsigned top=eb==1?0xffff:eb==2?0xaaaa:eb==4?0x8888:0x8080;
   w.ins(0x660fd7c4);w.byte(0xa9);w.word(nbytes<16?top&((1u<<nbytes)-1):top); // pmovmskb eax, xmm4; test eax, top
   w.require(0x74);
  }
  break;}

 case SimdSelect:{
  w.ins(0x4158);w.ins(0x5a5e);w.ins(0x4159);
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x31c9);
  int loop=w.n;
  w.ins(0x490fa3c9);
  w.byte(0x73);int pickF=w.n;w.byte(0);
  simdLoadElem(w,eb,false);
  w.byte(0xeb);int st=w.n;w.byte(0);
  w.put(pickF,w.n-pickF-1);
  w.ins(0x4989f2);w.ins(0x4889d6);
  simdLoadElem(w,eb,false);
  w.ins(0x4c89d6);
  w.put(st,w.n-st-1);
  simdStoreElem(w,eb);
  w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c2);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
  w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(lanes);
  w.byte(0x72);w.byte(loop-w.n-1);
  break;}

 case SimdToArray:{
  w.byte(0x5e);w.ins(0x4c89ff);w.ins(0x4157);
  w.ins(0x4981c7);w.word(8*(lanes+1));w.bump();
  w.ins(0x48c707);w.word(lanes);w.ins(0x4883c708);
  w.byte(0xb9);w.word(lanes);
  int loop=w.n;
  simdLoadElem(w,eb,sign);
  w.ins(0x488907);
  w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c708);
  w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
  break;}

 case SimdFromArray:{
  w.ins(0x4158);w.byte(0x5e);w.ins(0x4883c608);
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.byte(0xb9);w.word(lanes);
  int loop=w.n;
  w.ins(0x488b06);
  simdStoreElem(w,eb);
  w.ins(0x4883c608);w.ins(0x4883c7);w.byte(eb);
  w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
  break;}

 case SimdLane:{
  w.ins(0x595e);
  w.ins(0x4883f9);w.byte(lanes);w.require(0x72,BoundsTrap);
  if(eb==2)w.ins(0x4801c9);
  else if(eb==4)w.ins(0x48c1e102);
  else if(eb==8)w.ins(0x48c1e103);
  w.ins(0x4801ce);
  simdLoadElem(w,eb,sign);
  w.byte(0x50);break;}

 case SimdSwizzle:{
  w.ins(0x4158);w.ins(0x5a5e);
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x31c9);
  int loop=w.n;
  w.ins(0x0fb6040a);w.ins(0x3c10);
  w.byte(0x72);int inR=w.n;w.byte(0);
  w.ins(0x31c0);w.byte(0xeb);int st=w.n;w.byte(0);
  w.put(inR,w.n-inR-1);
  w.ins(0x4989c9);w.ins(0x4983e1f0);w.ins(0x4c01c8);w.ins(0x8a0406);
  w.put(st,w.n-st-1);
  w.ins(0x88040f);w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(nbytes);
  w.byte(0x72);w.byte(loop-w.n-1);
  break;}

 case SimdAlignr:{
  w.ins(0x4158);w.ins(0x415a);w.ins(0x5a5e);
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x31c9);
  int loop=w.n;
  w.ins(0x4889c8);w.ins(0x83e00f);w.ins(0x4c01d0);
  w.ins(0x4989c9);w.ins(0x4983e1f0);
  w.ins(0x4883f810);w.byte(0x73);int hi=w.n;w.byte(0);
  w.ins(0x4c01c8);w.ins(0x8a0406);w.byte(0xeb);int st1=w.n;w.byte(0);
  w.put(hi,w.n-hi-1);
  w.ins(0x4883e810);w.ins(0x4883f810);w.byte(0x73);int zr=w.n;w.byte(0);
  w.ins(0x4c01c8);w.ins(0x8a0402);w.byte(0xeb);int st2=w.n;w.byte(0);
  w.put(zr,w.n-zr-1);w.ins(0x31c0);
  w.put(st1,w.n-st1-1);w.put(st2,w.n-st2-1);
  w.ins(0x88040f);w.ins(0x48ffc1);w.ins(0x4883f9);w.byte(nbytes);
  w.byte(0x72);w.byte(loop-w.n-1);
  break;}

 case SimdWidenU8:{
  w.ins(0x4158);w.byte(0x5e);
  simdResolveDst(w,32);
  w.ins(0x4c89c7);w.byte(0xb9);w.word(16);
  int loop=w.n;
  w.ins(0x0fb606);w.ins(0x668907);
  w.ins(0x48ffc6);w.ins(0x4883c702);
  w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
  break;}

 case SimdShl:
 case SimdShr:{
  w.ins(0x4158);w.ins(0x5a5e);   // pop r8(dst), rdx(b), rsi(a)
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x41b9);w.word(lanes); // mov r9d, lanes
  int loop=w.n;
  simdLoadElem(w,eb,sign);
  w.ins(eb==1?0x0fb60a:eb==2?0x0fb70a:eb==4?0x8b0a:0x488b0a); // rcx = the count, as unsigned
  if(checked){w.ins(0x4883f9);w.byte(8*eb);w.require(0x72,ShiftTrap);} // cmp rcx, lane width
  else{w.ins(0x83e1);w.byte(8*eb-1);} // and ecx, lane width - 1
  w.ins(kind==SimdShl?0x48d3e0:(sign?0x48d3f8:0x48d3e8)); // shl/sar/shr rax, cl
  simdStoreElem(w,eb);
  w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c2);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
  w.ins(0x41ffc9);w.byte(0x75);w.byte(loop-w.n-1); // dec r9d; jnz loop
  break;}

 case SimdRotl:
 case SimdRotr:{
  // (v: vec, shift: u32, dst: ptr) -> vec (4B or 8B lanes)
  w.ins(0x4158);w.ins(0x595e);   // pop r8(dst), rcx(shift), rsi(v)
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x41b9);w.word(lanes);
  int loop=w.n;
  simdLoadElem(w,eb,false);
  if(eb==4)w.ins(kind==SimdRotl?0xd3c0:0xd3c8);     // rol/ror eax, cl
  else w.ins(kind==SimdRotl?0x48d3c0:0x48d3c8);     // rol/ror rax, cl
  simdStoreElem(w,eb);
  w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
  w.ins(0x41ffc9);w.byte(0x75);w.byte(loop-w.n-1);
  break;}

 case SimdReduceAdd:{
  w.byte(0x5e);                  // pop rsi (v)
  w.byte(0xb9);w.word(lanes);
  if(flt&&eb==2){
   w.ins(0x0fb706);              // movzx eax, word [rsi] (acc = lane[0])
   w.ins(0x41b9);w.word(lanes-1);// mov r9d, lanes-1
   w.ins(0x4883c602);            // add rsi, 2
   int loop=w.n;
   w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec0);
   w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec8);
   w.ins(0xf30f58c1660f7ec0ull);
   w.n=emitF16(w,F32ToF16);
   w.ins(0x4883c60241ffc9ull);
   w.ins(0x0f85);w.word(loop-(w.n+4));
  }else if(flt){
   w.ins(0x0f57c0);              // xorps xmm0, xmm0
   int loop=w.n;
   w.ins(eb==4?0xf30f5806:0xf20f5806); // addss/addsd xmm0, [rsi]
   w.ins(0x4883c6);w.byte(eb);
   w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
   w.ins(eb==4?0x660f7ec0:0x66480f7ec0); // movd eax/movq rax, xmm0
  }else{
   w.ins(0x4531c0);              // xor r8d, r8d
   int loop=w.n;
   simdLoadElem(w,eb,sign);
   w.ins(0x4901c0);              // add r8, rax
   w.ins(0x4883c6);w.byte(eb);
   w.ins(0xffc9);w.byte(0x75);w.byte(loop-w.n-1);
   w.ins(0x4c89c0);              // mov rax, r8
   if(eb==1)w.ins(sign?0x480fbec0:0x0fb6c0);
   else if(eb==2)w.ins(sign?0x480fbfc0:0x0fb7c0);
   else if(eb==4)w.ins(sign?0x4863c0:0x89c0);
  }
  w.byte(0x50);break;}

 case SimdPopcount:{
  w.ins(0x4158);w.byte(0x5e);    // pop r8(dst), rsi(v)
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);w.ins(0x41b9);w.word(lanes);
  int outer=w.n;
  simdLoadElem(w,eb,false);
  w.ins(0x4889c2);               // mov rdx, rax
  w.ins(0x31c0);                 // xor eax, eax
  int inner=w.n;
  w.ins(0x4885d2);               // test rdx, rdx
  w.byte(0x74);int done=w.n;w.byte(0);
  w.ins(0x488d4aff);             // lea rcx, [rdx-1]
  w.ins(0x4821ca);               // and rdx, rcx
  w.ins(0xffc0);                 // inc eax
  w.byte(0xeb);w.byte(inner-w.n-1);
  w.put(done,w.n-done-1);
  simdStoreElem(w,eb);
  w.ins(0x4883c6);w.byte(eb);w.ins(0x4883c7);w.byte(eb);
  w.ins(0x41ffc9);w.byte(0x75);w.byte(outer-w.n-1);
  break;}

 case SimdMadd:{
  w.ins(0x41585e5a);             // pop r8 (dst), pop rsi (b), pop rdx (a)
  simdResolveDst(w,nbytes);
  for(int off=0;off<nbytes;off+=16){
   if(!off)w.ins(0xf30f6f02);else{w.ins(0xf30f6f42);w.byte(off);} // movdqu xmm0, [rdx+off]
   if(!off)w.ins(0xf30f6f0e);else{w.ins(0xf30f6f4e);w.byte(off);} // movdqu xmm1, [rsi+off]
   w.ins(0x660ff5c1);            // pmaddwd xmm0, xmm1
   if(!off)w.ins(0xf3410f7f00ull);else{w.ins(0xf3410f7f40ull);w.byte(off);} // movdqu [r8+off], xmm0
  }
  break;}

 case SimdSdot:{
  w.ins(0x415841595f5eull);      // pop r8 (dst), pop r9 (b), pop rdi (a), pop rsi (acc)
  simdResolveDst(w,16);
  w.ins(0x31c9);                 // xor ecx, ecx
  int lp=w.n;
  w.ins(0x8b048e);               // mov eax, [rsi+rcx*4]
  w.ins(0x89cac1e202ull);        // mov edx, ecx; shl edx, 2
  for(int j=0;j<4;j++){
   w.ins(0x440fbe5417ull);w.byte(j); // movsx r10d, byte [rdi+rdx+j]
   w.ins(0x450fbe5c11ull);w.byte(j); // movsx r11d, byte [r9+rdx+j]
   w.ins(0x450fafd3);            // imul r10d, r11d
   w.ins(0x4401d0);              // add eax, r10d
  }
  w.ins(0x41890488);             // mov [r8+rcx*4], eax
  w.ins(0xffc183f904ull);        // inc ecx; cmp ecx, 4
  w.byte(0x72);w.byte((lp-(w.n+1))&0xff); // jb lp
  break;}

 case SimdNeg:{
  w.ins(0x41585e);               // pop r8 (dst), pop rsi (v)
  simdResolveDst(w,nbytes);
  if(flt){
   if(nbytes==4){
    w.ins(0x8b06);w.byte(0x35);w.word(0x80008000u);w.ins(0x418900);
   }else{
    w.ins(0x48b9);w.quad(eb==2?0x8000800080008000ull:eb==4?0x8000000080000000ull:0x8000000000000000ull);
    for(int off=0;off<nbytes;off+=8){
     if(!off)w.ins(0x488b06);else{w.ins(0x488b46);w.byte(off);}
     w.ins(0x4831c8);
     if(!off)w.ins(0x498900);else{w.ins(0x498940);w.byte(off);}
    }
   }
  }else{
   w.ins(0x4c89c7);              // mov rdi, r8
   w.byte(0xb9);w.word(lanes);   // mov ecx, lanes
   int lp=w.n;
   simdLoadElem(w,eb,true);
   w.ins(0x48f7d8);              // neg rax
   if(checked){if(eb==8)w.require(0x71);simdFits(w,eb,true);}
   simdStoreElem(w,eb);
   w.ins(0x4883c6);w.byte(eb);   // add rsi, eb
   w.ins(0x4883c7);w.byte(eb);   // add rdi, eb
   w.ins(0xffc9);                // dec ecx
   w.byte(0x75);w.byte((lp-(w.n+1))&0xff); // jnz lp
  }
  break;}

 case SimdFma:{
  w.ins(0x4158415b41595eull);    // pop r8(dst), r11(c), r9(b), rsi(a)
  simdResolveDst(w,nbytes);
  w.ins(0x4c89c7);               // mov rdi, r8
  w.ins(0x41b8);w.word(lanes);   // mov r8d, lanes
  int loop=w.n;
  w.ins(0x0fb706);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec0f30f5ac0ull);
  w.ins(0x410fb701);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ec8f30f5ac9ull);
  w.ins(0x410fb703);w.n=emitF16(w,F16ToF32);w.ins(0x660f6ed0f30f5ad2ull);
  w.ins(0xf20f59c1f20f58c2ull);  // mulsd xmm0, xmm1; addsd xmm0, xmm2
  w.ins(0x66480f7ec0);w.n=emitF16(w,F64ToF16);w.ins(0x668907);
  w.ins(0x4883c6024983c102ull);w.ins(0x4983c3024883c702ull);
  w.ins(0x41ffc8);w.ins(0x0f85);w.word(loop-(w.n+4));
  break;}

 case SimdNot:{
  w.ins(0x4158);                 // pop r8 (dst)
  w.byte(0x5e);                  // pop rsi (v)
  simdResolveDst(w,nbytes);
  if(nbytes==4){
   w.ins(0x8b06);                // mov eax, [rsi]
   w.ins(0xf7d0);                // not eax
   w.ins(0x418900);              // mov [r8], eax
  }else if(nbytes==8){
   w.ins(0x488b06);              // mov rax, [rsi]
   w.ins(0x48f7d0);              // not rax
   w.ins(0x498900);              // mov [r8], rax
  }else{
   w.ins(0x660f76c9);            // pcmpeqd xmm1, xmm1
   for(int off=0;off<nbytes;off+=16){
    if(!off){w.ins(0xf30f6f06);w.ins(0x660fefc1);w.ins(0xf3410f7f00ull);}
    else{w.ins(0xf30f6f46);w.byte(off);w.ins(0x660fefc1);w.ins(0xf3410f7f40ull);w.byte(off);}
   }
  }
  break;}
 default:
  w.ins(0x0f0b);break;
 }
 return w.n;
}
