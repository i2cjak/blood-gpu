#pragma once
#include "byte_ops.cuh"
// Arguments in source order: descriptor (by address for mut), index, value.
// Emit the same sequence for measurement and publication, including guards.
template<class W> D __noinline__ int emitBytes(W w,int op,int width){
 if(op==ByteZero){
   w.ins(0x58488b00);                  // pop rax; mov rax,[rax]
   w.ins(0x488b4808488b38);            // rcx=len; rdi=data
   w.ins(0x31c0f348ab6a00);            // xor eax,eax; rep stosq; push unit
   return w.n;
 }
 if(op==ByteWrite)w.byte(0x5a);        // rdx=value
 w.ins(0x5958);                         // rcx=index; rax=receiver
 if(op==ByteWrite)w.ins(0x488b00);
 w.ins(0x488d71);w.byte(width);         // rsi=index+width
 w.ins(0x4839ce);w.require(0x73,BoundsTrap);   // reject wrap
 w.ins(0x483b7008);w.require(0x76,BoundsTrap); // end <= len
 w.ins(0x488b00488d04c8);              // rax=data+8*index
 if(op==ByteRead){
   w.ins(0x31d2);
   for(int i=width-1;i>=0;i--){
     if(i!=width-1)w.ins(0x48c1e208); // shl rdx,8
     w.ins(0x8a50);w.byte(8*i);        // mov dl,[rax+8*i]
   }
   w.byte(0x52);
 }else{
   for(int i=0;i<width;i++){
     w.ins(0x0fb6fa488978);w.byte(8*i); // movzx edi,dl; mov [rax+8*i],rdi
     if(i+1<width)w.ins(0x48c1ea08);
   }
   w.ins(0x6a00);
 }
 return w.n;
}
