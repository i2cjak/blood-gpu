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
template<class W> D void regionPin(W&w){w.ins(0x4c893c25);w.word(Floor);} // mov [Floor], r15
template<class W> D void regionLoad(W&w,int id){ // rcx = max([slot id], [Floor])
 w.ins(0x488b8d);w.word(-40-8*id);
 w.ins(0x483b0c25);w.word(Floor);w.ins(0x480f420c25);w.word(Floor);}
// rax = result. Clobbers rcx, rsi and rdi.
template<class W> D __noinline__ int regionEnd(W w,int mark){
 regionLoad(w,mark>>2);
 if((mark&3)!=RegionFlat){
 // A record made here lies in [rcx, r15). Older ones and constants stay where they are.
 w.ins(0x4839c8721c);          // cmp rax, rcx; jb done
 w.ins(0x4c39f87317);          // cmp rax, r15; jae done
 w.ins(0x4889c64889cf);        // rsi = rax, rdi = rcx
 w.ins(0x4889c8488b0e);        // rax = rcx, rcx = [rsi]
 if((mark&3)==RegionWords)w.ins(0x48ffc1f348a5); // rcx+1 words
 else w.ins(0x4883c108f3a4);   // rcx+8 bytes
 w.ins(0x4989ff);w.ins(0xeb03);} // r15 = rdi; jmp end
 w.ins(0x4989cf);              // done: r15 = rcx
 return w.n;}
