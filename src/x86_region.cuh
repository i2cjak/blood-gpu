#pragma once
#include <climits>
#include "region.cuh"
#include "abi.cuh"
#include "buf_ops.cuh"
#include "rt_ops.cuh"
#include "mem_ops.cuh"
#include "simd_ops.cuh"
#include "x86_atomic.cuh"
constexpr int Floor=0x10000000+16; // address of the floor word, in the first heap words
D bool allocates(Job&g,Op u){
 int op=u.op;
 return op==Invoke?(g.d[u.a].region&3)!=RegionFlat:op==CallSlot||op==Dispatch||op==Pack||op==Cat||op==Show||
 op==Fill||op==ViewArray||op==BufOp||op==RtOp||op==MemOp||op==Copy||op==SimdOp||op==AtomicOp&&u.a==AtomicCas;}
// Whether u may store a pointer in memory that was there before.
D bool leaks(Job&g,Op u){
 int op=u.op;
 if(op==StoreInd)return u.a&&!flat(g,u.a); // no type: into a copy made just now
 if(op==Invoke)return !(g.d[u.a].region&RegionClean);
 if(op==BufOp)return u.a==BufSet||u.a==BufPush||u.a==BufGrow||u.a==BufGrowU8||u.a==BufCopySlice||u.a==BufCopyStr;
 return op==SetField||op==SetIndex||op==CallSlot||op==Dispatch||op==EnterClosure;}
constexpr int RegionDepth=12;
D void finishRegion(Decl&d,Function&f,bool any){
 f.mark=d.tag==Const?RegionConst:0;
 if(!any||d.region<=RegionClean||f.nl>=f.names)return;
 f.locals[f.nl]={-1,U64,Pinned,0,0};f.mark=4*f.nl+++(d.region&3);}
// Decides which loops release per pass, in one scan. Then adds the local that keeps where the heap
// stood, if d may release and has anything to release. A call that releases for itself leaves
// nothing behind when its result is flat.
D __noinline__ void enclose(Job&g,Decl&d,Function&f){
 constexpr int Deep=RegionDepth;
 struct{int at,low;bool leak,any;}loop[Deep];
 bool looped=f.mark,any=false;int n=0;
 f.mark=d.tag==Const?RegionConst:0;
 bool call=d.region>RegionClean&&f.nl<f.names;
 if(!looped&&!call)return;
 for(int j=0;j<f.no&&(looped||!any);j++){
 Op&u=f.ir[j];
 if(u.op==HeapMark){
 if(n<Deep)loop[n]={j,INT_MAX,false,false};else{loop[Deep-1].leak=true;u.op=HeapNop;}
 n++;continue;}
 if(u.op==HeapReset){
 if(--n>=Deep){u.op=HeapNop;continue;}
 auto&l=loop[n];Op&start=f.ir[l.at];
 if(d.tag==Const||!l.any||l.leak||U(l.low)<start.val)start.op=u.op=HeapNop;
 if(n){
 auto&outer=loop[n-1];outer.any|=l.any;outer.leak|=l.leak;if(l.low<outer.low)outer.low=l.low;}
 continue;}
 bool more=allocates(g,u);any|=more;
 if(!n||n>Deep)continue;
 auto&l=loop[n-1];l.any|=more;
 if(u.op==Store){if(u.a<l.low&&!flat(g,f.locals[u.a].ty))l.low=u.a;}
 else l.leak|=leaks(g,u);}
 finishRegion(d,f,any);}
template<class W> D void regionBegin(W&w,int mark){if(mark>0){w.ins(0x4c89bd);w.word(-40-8*(mark>>2));}}
template<class W> D void regionPin(W&w){w.fixed(0x4c893c25,Floor);} // mov [Floor], r15
constexpr int RegionSlot=7; // bytes of the first instruction of regionLoad
template<class W> D void regionFloor(W&w){w.fixed(0x483b0c25,Floor);w.fixed(0x480f420c25,Floor);}
template<class W> D void regionLoad(W&w,int id){ // rcx = max([slot id], [Floor])
 w.ins(0x488b8d);w.word(-40-8*id);regionFloor(w);}
// A test build (-DPOISON_HEAP) overwrites what a release gives back with 0xDD. Around the code that lowers r15, behind regionLoad.
template<class W> D void poisonOpen(W&w){
#ifdef POISON_HEAP
 w.ins(0x4157); // push r15
#endif
}
template<class W> D void poisonClose(W&w){
#ifdef POISON_HEAP
 w.ins(0x48873c24);w.ins(0x5150);             // xchg [rsp], rdi (the old r15); push rcx; push rax
 w.ins(0x4889f9);w.ins(0x4c89ff);w.ins(0x4829f9); // rcx = rdi; rdi = r15; rcx -= rdi
 w.ins(0x7604);w.ins(0xb0dd);w.ins(0xf3aa);   // jbe over the next two; mov al, 0xdd; rep stosb
 w.ins(0x58595f);                             // pop rax; pop rcx; pop rdi
#endif
}
// rax = result, rcx = where the heap goes back to. Clobbers rcx, rsi and rdi.
template<class W> D __forceinline__ void regionMove(W&w,int kind){
 if(kind!=RegionFlat){
 // A record made here lies in [rcx, r15). Older ones and constants stay where they are.
 w.ins(0x4839c8721c);          // cmp rax, rcx; jb done
 w.ins(0x4c39f87317);          // cmp rax, r15; jae done
 w.ins(0x4889c64889cf);        // rsi = rax, rdi = rcx
 w.ins(0x4889c8488b0e);        // rax = rcx, rcx = [rsi]
 if(kind==RegionWords)w.ins(0x48ffc1f348a5); // rcx+1 words
 else w.ins(0x4883c108f3a4);   // rcx+8 bytes
 w.ins(0x4989ff);w.ins(0xeb03);} // r15 = rdi; jmp end
 w.ins(0x4989cf);}             // done: r15 = rcx
template<class W> D __noinline__ int regionEnd(W w,int mark){
 regionLoad(w,mark>>2);poisonOpen(w);regionMove(w,mark&3);poisonClose(w);
 return w.n;}
// The heap pointer leaves one place (released) or has arrived at another, in a program that counts bytes.
template<class W> D void countMove(W&w,bool released){ // add or sub [HeapCounts+16], r15
 w.ins(released?0x4c013c25:0x4c293c25);w.word(HeapCounts+16);}
// A function that C calls gets a heap of its own, and gives it back.
template<class W> D void backEnter(W&w){
 w.fixed(0x4c8b3c25,BackHeap);                      // mov r15, [BackHeap]
 w.ins(0x498d87);w.word(BackBytes);w.fixed(0x48890425,Heap+8); // lea rax, [r15+BackBytes]; mov [limit], rax
 w.ins(0x89e025);w.word(BackSpan-1);w.ins(0xc1e0044901c7); // eax = (rsp & BackSpan-1) * 16; add r15, rax
 if(w.threads()){ // the first function of a thread gets the rest of its heap
  w.fixed(0x488b0425,ThreadHeap);w.ins(0x4885c0741d);w.ins(0x4989c7); // rax = [ThreadHeap]; test rax, rax; je past it; mov r15, rax
  w.fixed(0x488b0425,ThreadLimit);w.fixed(0x48890425,Heap+8);w.ins(0x31c0);w.fixed(0x48890425,ThreadHeap);}} // the limit; once only
template<class W> D void backLeave(W&w,bool counted){
 w.byte(0x58);w.fixed(0x8f0425,Floor);w.fixed(0x8f0425,Heap+8); // pop rax; pop [floor]; pop [limit]
 if(counted)countMove(w,true);
 if(w.threads()){ // for pthread_join: a callback has its heap below that of the thread's function, so this one counts
  w.fixed(0x4c393c25,ThreadUsed);w.ins(0x7308);w.fixed(0x4c893c25,ThreadUsed); // cmp [used], r15; jae past it; mov [used], r15
  w.fixed(0x48ff0425,ThreadLeft);}                                         // inc qword [left]
 w.ins(0x415f);                                     // pop r15
 if(counted)countMove(w,false);
 w.ins(0x415e415d415c);w.ins(0x5b5dc3);}            // pop the other five; ret
