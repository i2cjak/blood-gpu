#pragma once
#include "counter.cuh"
// A buffer that grows moves to a new block, and the old one stays as it is until the heap goes back behind it. So a
// secret that was pushed item by item outlived its wipe, which only sees the last block. In a program that wipes memory
// each buffer operation that can grow therefore calls a routine that also clears the block it leaves, all of it, since
// items that were popped are still there. Other images stay as they are. This comes before the counters, which then find
// no heap check in the growth, so the routine counts for them.
template<class W> D void wipeRoutine(W&w,bool counted){
 w.ins(0x488b32);w.ins(0x4c89ff);                   // rsi = old block; rdi = new one
 w.ins(0xff7210);                                   // push the old capacity
 w.ins(0x48893a4c894a10);w.ins(0x4f8d3ccf);
 w.bump();
 if(counted){w.ins(0x48ff0425);w.word(HeapCounts);} // inc qword [allocations]
 w.byte(0x56);w.ins(0xf348a5);                      // push rsi; rep movsq
 w.ins(0x5f59);                                     // pop rdi; pop rcx
 w.ins(0x5031c0);w.ins(0xf348ab);w.ins(0x58c3);     // push rax; xor eax, eax; rep stosq; pop rax; ret
}
KERNEL void wipeStart(Job g,int blob){
 if(g.r->error)return;
 if(blob+RoutineBytes>g.room-32){g.error(8,g.n);return;}
 Writer w{g.out,g.r->bytes,g.r->features&StartsThreads?Base:0};
 while(w.n<blob)w.byte(0);
 wipeRoutine(w,g.r->features&ReachedCounter);
 auto p=(Elf64_Phdr*)(g.out+sizeof(Elf64_Ehdr));
 p[0].p_filesz=p[0].p_memsz=w.n;
 g.r->bytes=w.n;
}
// base: where code runs in a program that starts threads, else 0. What growBlock writes depends on its place only then.
D __noinline__ bool wipeOp(unsigned char*code,int base,int routine,int first,int end){
 unsigned char block[48];Writer b{block,0};growBlock(b);
 for(int at=first;at+b.n<=end;at++){
   if(base){Writer here{block,0,base+at};growBlock(here);}
   int q=0;while(q<b.n&&code[at+q]==block[q])q++;
   if(q<b.n)continue;
   Writer w{code,0};toRoutine(w,at,at+b.n,routine);return true;}
 return false;}
KERNEL void wipeGrowth(Job g,ReachList list,int blob){
 if(g.r->error)return;
 int n=*list.count;
 for(int k=blockIdx.x;k<n;k+=gridDim.x){
   int i=list.ids[k];if(!g.d[i].hasBody())continue;
   Function&h=g.f[i];
   for(int j=threadIdx.x;j<h.no;j+=blockDim.x){
     Op u=h.ir[j];
     if(u.op==BufOp&&(u.a==BufPush||u.a==BufGrow||u.a==BufGrowU8)&&!wipeOp(g.out+h.start,g.r->features&StartsThreads?Base+h.start:0,blob-h.start,h.pc[j],h.pc[j+1]))
       g.error(InvalidCodeOffset,g.n);}
 }
}
// Called only after the report download confirms that a wipe is reached.
inline void publishWipe(Job g,ReachList list,Report&r){
 int blob=(r.bytes+15)&~15;
 wipeStart<<<1,1>>>(g,blob);
 wipeGrowth<<<256,64>>>(g,list,blob);
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}
