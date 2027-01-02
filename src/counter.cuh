#pragma once
#include "thread.cuh"
// std.perf.heap_allocs, heap_bytes and buffer_copies. Nothing counts in a normal image. When a program reaches one of
// them, its finished image is changed in place, as finishWorker does for threads: each heap check becomes a call of a
// routine that makes the check and counts, and so does each place where the heap pointer goes back. The code keeps its
// length, so no offset moves. An allocation is one heap check that passed. The bytes are those that the heap pointer
// went forward: where it stands, less where it started, and what was released on the way.
// Such an image has one thread: selectWorker refuses a program with threads that holds MemHeapCount, and
// countRoutines one that starts them itself with pthread_create.
enum {CountAlloc,CountCopy,RewindFlat,RewindWords,RewindBytes,EnterBack,LeaveBack,CountStart,CountRoutines};
constexpr int RoutineBytes=80;
D void countRoutine(Job&g,Writer&w,int which){
 if(which==CountAlloc||which==CountCopy){
   w.bump();
   w.ins(0x48ff0425);w.word(HeapCounts);              // inc qword [allocations]
   if(which==CountCopy){w.ins(0x48ff0425);w.word(HeapCounts+8);}
   w.byte(0xc3);return;}
 if(which==LeaveBack){backLeave(w,true);return;}
 if(which==CountStart){
   countMove(w,false);                                // the startup code called, so main returns to it
   w.byte(0xe9);w.word(g.f[g.r->entry].start-w.n-4);return;}
 if(which!=EnterBack)regionFloor(w);
 countMove(w,true);
 if(which==EnterBack)backEnter(w);
 else regionMove(w,which==RewindFlat?RegionFlat:which==RewindWords?RegionWords:RegionBytes);
 countMove(w,false);
 w.byte(0xc3);
}
// Writes the routines behind the code, at blob, and sends the startup code through the last one.
KERNEL void countRoutines(Job g,int blob){
 if(g.r->error)return;
 if(g.r->features&StartsThreads){g.error(5,g.n);return;}
 int end=blob+RoutineBytes*CountRoutines,call=mainCall(g);
 if(end>g.room-32){g.error(8,g.n);return;}
 if(call<0){g.error(InvalidCodeOffset,g.n);return;}
 Writer w{g.out,g.r->bytes};
 while(w.n<blob)w.byte(0);
 for(int k=0;k<CountRoutines;k++){
   countRoutine(g,w,k);
   if(w.n>blob+RoutineBytes*(k+1)){g.error(InvalidCodeOffset,g.n);return;}
   while(w.n<blob+RoutineBytes*(k+1))w.byte(0xcc);
 }
 w.patch(call+1,blob+RoutineBytes*CountStart-call-5);
 auto p=(Elf64_Phdr*)(g.out+sizeof(Elf64_Ehdr));
 p[0].p_filesz=p[0].p_memsz=end;
 g.r->bytes=end;
}
// Replaces the code from at to end, which is at least five bytes long, by a call of a routine, or a jump to it.
D void toRoutine(Writer&w,int at,int end,int target,int opcode=0xe8){
 w.n=at;w.byte(opcode);w.word(target-at-5);threadNops(w,w.n,end);}
D __noinline__ void countOp(unsigned char*code,int blob,Op u,int mark,int first,int end){
 Writer w{code,0};
 auto routine=[&](int k){return blob+RoutineBytes*k;};
 if(u.op==HeapReset){toRoutine(w,first+RegionSlot,end,routine(RewindFlat));return;}
 if(u.op==Ret||u.op==RetOk){
   if(mark<=0)return;
   int kind=mark&3,len=regionEnd(Writer{nullptr,0},mark); // behind pop rax
   toRoutine(w,first+1+RegionSlot,first+1+len,routine(kind==RegionFlat?RewindFlat:kind==RegionWords?RewindWords:RewindBytes));
   return;}
 if(u.op==RtOp&&u.a==RtCBack){ // the check in case 8 takes no memory
   if(u.val==7)toRoutine(w,first,end,routine(LeaveBack),0xe9);
   if(u.val==6){Writer size{nullptr,0};backEnter(size);toRoutine(w,end-size.n,end,routine(EnterBack));}
   return;}
 if(u.op==Constant||u.op==Bytes)return; // text of the program
 unsigned char check[32];Writer c{check,0};c.bump();
 int copy=u.op==BufOp&&u.a==BufClone;
 for(int at=first;at+c.n<=end;at++){
   if(code[at]!=check[0])continue;
   int q=1;while(q<c.n&&code[at+q]==check[q])q++;
   if(q<c.n)continue;
   toRoutine(w,at,at+c.n,routine(copy?CountCopy:CountAlloc));at+=c.n-1;}
}
KERNEL void countHeap(Job g,ReachList list,int blob){
 if(g.r->error)return;
 int n=*list.count;
 for(int k=blockIdx.x;k<n;k+=gridDim.x){
   int i=list.ids[k];if(!g.d[i].hasBody())continue;
   Function&h=g.f[i];
   for(int j=threadIdx.x;j<h.no;j+=blockDim.x)
     countOp(g.out+h.start,blob-h.start,h.ir[j],h.mark,h.pc[j],h.pc[j+1]);
 }
}
// Called only after the report download confirms that a counter is reached.
inline void publishCounter(Job g,ReachList list,Report&r){
 int blob=(r.bytes+15)&~15;
 countRoutines<<<1,1>>>(g,blob);
 countHeap<<<256,64>>>(g,list,blob);
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}
