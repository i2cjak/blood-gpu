#pragma once
#include "buf_ops.cuh"
// A stable handle points to {data, len, cap}. Each element is one canonical
// stack word, including handles to wider values. Slices borrow the same
// storage and use the same indexed ops. Bytes are packed at string boundaries.
// Moves the items to a new block: rdx = header, rcx = live items, r9 = new capacity. In a program that wipes memory a
// call of a routine takes the place of this code, see wipe.cuh.
template<class W> D void growBlock(W&w){
 w.ins(0x488b324c89ff);w.ins(0x48893a4c894a10);
 w.ins(0x4f8d3ccf);w.bump();w.ins(0xf348a5);}
// Pass Writer by value so the caller can keep its counter in a register.
template<class W> D __noinline__ int emitBuf(W w,int kind,U){
 switch(kind){
 case BufNew:case BufFilled:
   // Reject counts >= 2^60 before scaling. Adding at most 2^63-8
   // bytes to a user address cannot wrap. bump checks the actual limit.
   if(kind==BufFilled){
     w.ins(0x58594889ce);w.ins(0x48c1ee3c);w.require(0x74,HeapTrap);
   }
   else w.ins(0x31c9);
   w.ins(0x4157498d7f18);         // push header; rdi = data
   w.ins(0x4c8d3ccf);w.bump();
   w.ins(0x48897fe848894ff0);w.ins(0x48894ff8);
   if(kind==BufFilled)w.ins(0xf348ab);
   break;
 case BufClone:
   // Copy only the live prefix. A source handle has already passed the
   // heap size checks. Both descriptors and backing words are independent.
   w.ins(0x5e488b4e08488b36); // pop rsi; rcx = length; rsi = data
   w.ins(0x4157498d7f18);     // push new handle; rdi = new data
   w.ins(0x4c8d3ccf);w.bump();
   w.ins(0x48897fe848894ff0);w.ins(0x48894ff8f348a5);
   break;
 case BufLen:w.ins(0x58ff7008);break;
 case BufGet:case BufSet:case BufSwap:
   if(kind!=BufGet)w.byte(0x58); // value or second index
   w.ins(0x595a483b4a08);w.require(0x72,BoundsTrap);
   if(kind==BufSwap){w.ins(0x483b4208);w.require(0x72,BoundsTrap);}
   w.ins(0x488b12);
   if(kind==BufGet)w.ins(0xff34ca);
   else{
     if(kind==BufSwap){
       w.ins(0x488b34ca488b3cc2);w.ins(0x488934c24889f8);
     }
     w.ins(0x488904ca6a00);
   }
   break;
 case BufPop:
   w.ins(0x5a488b4a084885c9);w.require(0x75,BoundsTrap);
   w.ins(0x48ffc948894a08);w.ins(0x488b12ff34ca);break;
 case BufDropFrom:
   // The prefix has already moved out. Consume the entire handle after
   // checking start <= len. Its backing words belong to the enclosing region.
   w.ins(0x595a483b4a08);w.require(0x76,BoundsTrap);
   w.ins(0x31c0488902);w.ins(0x4889420848894210);w.byte(0x50);break;
 case BufTruncate:
   w.ins(0x595a483b4a08);w.ins(0x730448894a086a00);break;
 case BufPush:case BufGrow:case BufGrowU8:{
   // rdx header, rcx live prefix, r8 requested capacity, rax appended item.
   if(kind==BufPush){
     w.ins(0x585a488b4a08);w.ins(0x4c8d4101);
   }else{
     w.ins(0x4158595a483b4a08);w.require(0x76,BoundsTrap);
     w.ins(0x4c39c1);w.require(0x76,BoundsTrap);
   }
   w.ins(0x4c3b42100f86);int enough=w.n;w.word(0);
   // Allocate max(requested, 2*cap). Check before scaling to avoid wrap.
   w.ins(0x4c8b4a104d01c9);w.ins(0x4d39c14d0f42c8);
   w.ins(0x4c89ce48c1ee3c);w.require(0x74,HeapTrap);
   growBlock(w);
   w.patch(enough,w.n-enough-4);
   if(kind==BufPush)w.ins(0x488b324a8944c6f8);
   if(kind==BufPush||kind==BufGrowU8)w.ins(0x4c894208);
   w.ins(0x6a00);break;}
 case BufSlice:
   w.ins(0x58595a483b4208);w.require(0x76,BoundsTrap);
   w.ins(0x4839c1);w.require(0x76,BoundsTrap);
   w.ins(0x4829c8488b12);w.ins(0x488d14ca4c89ff);
   w.ins(0x41574983c718);w.bump();
   w.ins(0x48891748894708);w.ins(0x48894710);break;
 case BufIntoStr:
   w.ins(0x595a483b4a08);w.require(0x76,BoundsTrap);
   w.ins(0x488b324c89ff4157);w.ins(0x4d8d7c0f08);w.bump();
   w.ins(0x4889c848abe308);w.ins(0x48adaa48ffc975f8);break;
 case BufCopyWithin:case BufCopySlice:case BufCopyStr:{
   // rcx count, rax source offset, r8 destination offset, rdx destination.
   w.ins(0x5958);
   if(kind!=BufCopyWithin)w.byte(0x5e);
   w.ins(0x41585a);
   if(kind==BufCopyWithin)w.ins(0x4889d6);
   w.ins(kind==BufCopyStr?0x488b3e:0x488b7e08);
   w.ins(0x4829c7);w.require(0x73,BoundsTrap);
   w.ins(0x4839f9);w.require(0x76,BoundsTrap);
   w.ins(0x488b7a104c29c7);w.require(0x73,BoundsTrap);
   w.ins(0x4839f9);w.require(0x76,BoundsTrap);
   w.ins(0x488b3a4a8d3cc7);
   w.ins(0x4901c84c3b4208);w.ins(0x76044c894208);
   if(kind==BufCopyStr){
     w.ins(0x488d740608e307);w.ins(0x31c0ac48abe2f9);
   }else{
     w.ins(0x488b36488d34c6);
     // Descending copy when dst > src. Restore the direction flag.
     w.ins(0x4839f7760b);w.ins(0x488d74cef8);w.ins(0x488d7ccff8fd);
     w.ins(0xf348a5fc);
   }
   w.ins(0x6a00);break;}
 default:w.ins(0x0f0b);
 }
 return w.n;
}
