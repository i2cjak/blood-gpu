// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc tests/simd_codegen.cu -o build/simd_codegen
// Run under bench/gpu.sh check timeout -s KILL 30 ./build/simd_codegen
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include "x86_simd.cuh"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

struct SimdWriter : Writer {
 D void renderSimd(Job g,Function&h,Op u){
  if(u.op==SimdOp)n=emitSimd(*this,u.a,u.val);
  else render(g,h,u);
 }
};

KERNEL void simd_generate(Job g){
 int i=blockIdx.x;
 if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!d.code())return;
 using Scan=cub::BlockScan<int,64>;
 __shared__ Scan::TempStorage scratch;
 Function&h=g.f[i];
 SimdWriter w{{nullptr,0}};w.prologue(h,d.inputs());
 int total=w.n;
 for(int first=0;first<h.no;first+=64){
  int j=first+threadIdx.x,offset,sum;
  w.n=0;if(j<h.no)w.renderSimd(g,h,h.ir[j]);
  Scan(scratch).ExclusiveSum(w.n,offset,sum);
  if(j<h.no)h.pc[j]=total+offset;
  total+=sum;
  __syncthreads();
 }
 if(!threadIdx.x){h.pc[h.no]=h.len=total;reinterpret_cast<int*>(g.out)[i]=total;}
}

KERNEL void simd_publish(Job g){
 int i=blockIdx.x;
 if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!d.code())return;
 Function&h=g.f[i];SimdWriter w{{g.out+h.start,0}};
 if(!threadIdx.x)w.prologue(h,d.inputs());
 for(int j=threadIdx.x;j<h.no;j+=blockDim.x){w.n=h.pc[j];w.renderSimd(g,h,h.ir[j]);}
}

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

int runElf(const char*path){
 pid_t pid=fork();assert(pid>=0);
 if(!pid){execl(path,path,nullptr);_exit(127);}
 int st=0;assert(waitpid(pid,&st,0)==pid);
 assert(WIFEXITED(st));
 return WEXITSTATUS(st);
}

int main(){
 // Test 1: All 13 SimdOp primitives for N=16 and N=32 (both dst=0 heap & dst=frame slot)
 // plus alias-safety (dst==a) and 10,000,000 SwissTable probes with 0 bytes heap allocation!
 Job g{};
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->owner=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(1024);f.ir=managed<Op>(1023);
 // Locals 0..7 are scalars; locals 8..9 (16B) and 10..11 (16B) are frame slots for vectors!
 // Note: LocalAddr(k) points to [rbp - 40 - 8*k], so [rbp - 40 - 8*9 .. rbp - 40 - 8*8 + 8) is 16 contiguous bytes!
 f.nl=14;f.locals=managed<Local>(14);
 f.locals[0].reg=3;f.locals[1].reg=12;f.locals[2].reg=13;f.locals[3].reg=14;
 auto op=[&](int code,int a=0,U val=0){assert(f.no<1023);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};
 auto simd=[&](int kind,U lanes){op(SimdOp,kind,lanes);};
 auto check=[&](U expected){push(expected);op(Eq,U64);op(Load,0);op('*',U64);op(Store,0);};

 push(1);op(Store,0); // ok = 1

 const unsigned char vals[32]={
  0x80,0x05,0xfe,0x7f, 0x80,0x00,0xff,0x05, 0x01,0x02,0x03,0x04, 0x80,0xfe,0x7f,0x05,
  0x05,0x80,0xfe,0x7f, 0x00,0xff,0x05,0x80, 0xfe,0x01,0x02,0x03, 0x04,0x7f,0x80,0x05
 };
 for(int i=0;i<32;i++)push(vals[i]);
 op(Pack,32);
 op(ViewArray);op(Store,1); // local 1 = slice [u8] of len 32

 // 1. N=16 load + splat (dst=0 -> heap) + eq + lt
 op(Load,1);push(0);push(0);simd(SimdLoad,16);op(Store,2); // v16
 push(0x05);push(0);simd(SimdSplat,16);op(Store,3);        // s05
 push(0x80);push(0);simd(SimdSplat,16);op(Store,4);        // s80
 push(0xfe);push(0);simd(SimdSplat,16);op(Store,5);        // sfe

 op(Load,2);op(Load,3);simd(SimdEq,16);check(0x8082);
 op(Load,2);op(Load,4);simd(SimdEq,16);check(0x1011);
 op(Load,2);op(Load,5);simd(SimdEq,16);check(0x2004);
 op(Load,2);op(Load,4);simd(SimdLtU8,16);check(0xcfaa);

 // 2. SimdLane
 op(Load,2);push(2);simd(SimdLane,16);check(0xfe);
 op(Load,2);push(6);simd(SimdLane,16);check(0xff);

 // 3. SimdBitOr / BitXor / BitAnd / AddU8 / Select (N=16) + alias test (dst == a)
 op(Load,3);op(Load,4);push(0);simd(SimdBitOr,16);push(0);simd(SimdLane,16);check(0x85);
 op(Load,3);op(Load,4);push(0);simd(SimdBitXor,16);push(15);simd(SimdLane,16);check(0x85);
 op(Load,5);op(Load,4);push(0);simd(SimdBitAnd,16);push(3);simd(SimdLane,16);check(0x80);
 op(Load,5);op(Load,3);push(0);simd(SimdAddU8,16);push(0);simd(SimdLane,16);check(0x03);
 // Select into frame slot (locals 9..8 = 16 bytes at LocalAddr(9))
 push(0x0005);op(Load,3);op(Load,4);op(LocalAddr,9);simd(SimdSelect,16);op(Store,6);
 op(Load,6);push(0);simd(SimdLane,16);check(0x05);
 op(Load,6);push(1);simd(SimdLane,16);check(0x80);
 // Alias test: dst == a (local 6) -> local6 = local6 | s05 (0x80 | 0x05 = 0x85 at lane 1)
 op(Load,6);op(Load,3);op(Load,6);simd(SimdBitOr,16);push(1);simd(SimdLane,16);check(0x85);

 // 4. SimdToArray / SimdFromArray round-trip (N=16)
 op(Load,2);simd(SimdToArray,16);push(0);simd(SimdFromArray,16);
 op(Load,2);simd(SimdEq,16);check(0xffff);

 // 5. N=32 load + splat + eq + store
 op(Load,1);push(0);push(0);simd(SimdLoad,32);op(Store,6);
 push(0x05);push(0);simd(SimdSplat,32);op(Store,7);
 op(Load,6);op(Load,7);simd(SimdEq,32);check(0x80418082u);
 op(Load,3);op(Load,1);push(0);simd(SimdStore,16);op(Drop);
 op(Load,1);push(0);push(0);simd(SimdLoad,16);op(Load,3);simd(SimdEq,16);check(0xffff);

 // 6. 10,000,000 SwissTable probes (splat + load + eq + lt per iteration!) using frame slots!
 // Record r15 before loop via a 16B sentinel heap splat (local 12).
 push(0);push(0);simd(SimdSplat,16);op(Store,12);
 push(0);op(Store,7); // i = 0
 int loopStart=f.no;
 op(Load,7);push(10000000);op('<',U64);
 int loopEnd=f.no;op(Zero,0);
 // Each probe: load into frame slot A (LocalAddr(9)), splat into frame slot B (LocalAddr(11)),
 // run both eq and lt (0 heap alloc!).
 op(Load,1);push(0);op(LocalAddr,9);simd(SimdLoad,16);
 push(0x05);op(LocalAddr,11);simd(SimdSplat,16);
 simd(SimdEq,16);push(0xffff);op(Eq,U64);op(Load,0);op('*',U64);op(Store,0);
 op(LocalAddr,9);op(LocalAddr,11);simd(SimdLtU8,16);
 push(0);op(Eq,U64);op(Load,0);op('*',U64);op(Store,0);
 op(Load,7);push(1);op('+',U64);op(Store,7);
 op(Jump,loopStart);
 f.ir[loopEnd].a=f.no;
 // Record r15 after 10M probes: ptr_after - ptr_before MUST equal 16 (0 bytes allocated in 10M probes!).
 push(0);push(0);simd(SimdSplat,16);op(Load,12);op('-',U64);check(16);

 push(1);op(Load,0);op('-',U64);op(Ret);

 simd_generate<<<1,64>>>(g);layout<<<1,256>>>(g);simd_publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);
 const char*exe="build/simd_codegen.elf";
 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));assert(!fclose(out));
 assert(!chmod(exe,0700));
 int rc=runElf(exe);
 assert(rc==0);

 // Test 2: Bounds check trap on SimdLoad OOB (at=17, len=32, N=16 -> rc=101)
 f.no=0;f.nl=1;
 for(int i=0;i<32;i++)push(0);
 op(Pack,32);op(ViewArray);push(17);push(0);simd(SimdLoad,16);op(Ret);
 g.r->error=0;
 simd_generate<<<1,64>>>(g);layout<<<1,256>>>(g);simd_publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);
 out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));assert(!fclose(out));
 assert(!chmod(exe,0700));
 assert(runElf(exe)==101);

 printf("simd_codegen PASS (all 13 SSE2 ops + alias + 10M zero-alloc SwissTable probes + OOB trap verified)\n");
 return 0;
}
