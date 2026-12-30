// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc tests/heap_ceiling.cu -o build/heap_ceiling
// Verifies startup 16 GiB NORESERVE mmap arena (272 MB of allocations, plus constrained-address-space fallbacks).
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

// Limit the generated executable alone. Its static RW segment consumes
// 64 MiB, so 96 MiB total leaves no room for even the minimum mmap.
void run(const char*exe,int limitMiB,bool exhausted){
 int pipes[2];assert(pipe(pipes)==0);
 pid_t pid=fork();assert(pid>=0);
 if(!pid){
   close(pipes[0]);
   if(dup2(pipes[1],STDERR_FILENO)<0)_exit(126);
   close(pipes[1]);
   if(limitMiB){
     rlim_t bytes=rlim_t(limitMiB)<<20;
     rlimit cap{bytes,bytes};
     if(setrlimit(RLIMIT_AS,&cap))_exit(125);
   }
   execl(exe,exe,nullptr);_exit(127);
 }
 close(pipes[1]);
 char msg[128]={};
 int st=0;assert(waitpid(pid,&st,0)==pid);
 ssize_t n=read(pipes[0],msg,sizeof(msg)-1);close(pipes[0]);
 assert(n>=0&&WIFEXITED(st)&&WEXITSTATUS(st)==(exhausted?101:0));
 assert(!strcmp(msg,exhausted?"blood trap: heap_exhaustion\n":""));
}

int main(){
 Job g{};
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->owner=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(256);f.ir=managed<Op>(255);
 f.nl=2;f.locals=managed<Local>(2);
 f.locals[0].reg=3;f.locals[1].reg=12;
 auto op=[&](int code,int a=0,U val=0){assert(f.no<255);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};

 // Loop 2,000,000 times allocating a 16-word record (136 B each = 272 MB > old 64 MB cap!).
 push(0);op(Store,0); // i = 0
 push(0);op(Store,1); // sum = 0
 int loopStart=f.no;
 op(Load,0);int bound=f.no;push(2000000);op('<',U64);
 int loopEnd=f.no;op(Zero,0);
 for(int k=0;k<16;k++)push(k+1);
 op(Pack,16);
 op(Field,15); // reads 16
 op(Load,1);op('+',U64);op(Store,1);
 op(Load,0);push(1);op('+',U64);op(Store,0);
 op(Jump,loopStart);
 f.ir[loopEnd].a=f.no;

 // Check sum == 2,000,000 * 16 == 32,000,000 -> exit 0, else exit 1.
 op(Load,1);int expected=f.no;push(32000000);op(Ne,U64);op(Ret);

 const char*exe="build/heap_ceiling.elf";
 auto compile=[&](){
 generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);

 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));assert(!fclose(out));
 assert(!chmod(exe,0700));

 };
 compile();
 run(exe,0,false);
 run(exe,640,false); // retry until a 512 MiB mapping succeeds
 run(exe,96,true);   // static fallback cannot accommodate 272 MB
 f.ir[bound].val=1000;f.ir[expected].val=16000;
 g.r->bytes=0;
 compile();
 run(exe,96,false);  // static fallback permits small allocations
 puts("heap_ceiling PASS (272 MB, reduced mmap, static fallback success and exhaustion)");
}
