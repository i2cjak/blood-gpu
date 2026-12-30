// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/large_alloc.cu -o build/large_alloc
// bench/gpu.sh check build/large_alloc [--static]   (--static forces the fallback with RLIMIT_AS)
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include <cassert>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(int n=1){
 T*p;GPU(cudaMallocManaged(&p,sizeof(T)*n));memset(p,0,sizeof(T)*n);return p;
}
int main(int argc,char**argv){
 bool small=argc==2&&!strcmp(argv[1],"--static");
 Job g{};g.r=managed<Report>();g.r->nf=1;g.d=managed<Decl>();g.d->tag=Fn;g.d->owner=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.ir=managed<Op>(64);f.pc=managed<int>(65);
 f.nl=1;f.locals=managed<Local>();f.locals[0].reg=3;
 auto op=[&](int code,int a=0,U v=0){assert(f.no<64);f.ir[f.no++]={code,a,v};};
 auto push=[&](U value){op(Push,0,value);};
 auto run=[&](bool trap){
   op(Ret);
   generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
   GPU(cudaDeviceSynchronize());assert(!g.r->error);
   char name[]="build/large-XXXXXX";int fd=mkstemp(name);assert(fd>=0);
   assert(write(fd,g.out,g.r->bytes)==g.r->bytes);assert(!fchmod(fd,0700));assert(!close(fd));
   int io[2];assert(!pipe(io));pid_t child=fork();assert(child>=0);
   if(!child){close(io[0]);dup2(io[1],2);close(io[1]);
     if(small){
       rlimit cap{96u<<20,96u<<20};
       if(setrlimit(RLIMIT_AS,&cap))_exit(125);
     }
     execl(name,name,nullptr);_exit(127);
   }
   close(io[1]);char msg[128]={};int rc;assert(waitpid(child,&rc,0)==child);
   assert(read(io[0],msg,127)>=0);close(io[0]);unlink(name);
   assert(WIFEXITED(rc)&&WEXITSTATUS(rc)==(trap?101:42));
   assert(!strcmp(msg,trap?"blood trap: heap_exhaustion\n":""));f.no=0;
 };
 constexpr U bytes=(64ull<<20)+8, words=bytes/8;
 push(words);push(42);op(BufOp,BufFilled);push(words-1);op(BufOp,BufGet);run(small);
 op(BufOp,BufNew);op(Store);
 op(Load);push(0);push(words);op(BufOp,BufGrowU8);op(Drop);
 op(Load);push(words-1);push(42);op(BufOp,BufSet);op(Drop);
 op(Load);push(words-1);op(BufOp,BufGet);run(small);
 push(bytes);op(MemOp,MemAlloc);op(Store);
 op(Load);push(bytes-1);push(42);op(MemOp,MemStoreU8);op(Drop);
 op(Load);push(bytes-1);op(MemOp,MemLoadU8);run(small);
 // Two packed byte spans of half the static heap would already exhaust it.
 push(bytes);op(MemOp,MemAlloc);op(Store);
 op(Load);push(bytes-1);push(42);op(MemOp,MemStoreU8);op(Drop);
 op(Load);push(bytes);push(bytes);op(MemOp,MemStrFromParts);
 push(8+bytes-1);op(MemOp,MemLoadU8);run(small);
 for(U n:{1ull<<60,1ull<<61,1ull<<63,~0ull}){
   push(n);push(42);op(BufOp,BufFilled);run(true);
   op(BufOp,BufNew);push(0);push(n);op(BufOp,BufGrow);run(true);
   push(n);op(MemOp,MemAlloc);run(true);
   push(0);push(n);push(n);op(MemOp,MemStrFromParts);run(true);
 }
 printf("4 large allocations and 16 oversized requests passed (%s heap)\n",small?"static":"dynamic");
}
