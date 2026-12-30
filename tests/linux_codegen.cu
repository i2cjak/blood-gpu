// nvcc -arch=sm_120 -std=c++17 -Isrc tests/linux_codegen.cu -o build/linux_codegen
// Run build/linux_codegen from the repository root under the GPU lock.
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "x86.cuh"
#include <cassert>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
int main(){
 Job g{};
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->needs=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(256);f.ir=managed<Op>(255);
 auto op=[&](int code,int a=0,U val=0){assert(f.no<255);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};
 auto sys=[&](int nr,U count=0){op(LinuxOp,nr,count);};
 auto arg=[&](int i){sys(LinuxArgv);op(Field,i-1);};
 // Keep a running boolean. Any failed operation makes the executable exit 1.
 auto check=[&](U x,int cmp=Eq){push(x);op(cmp,I64);op('*',U64);};
 push(1);sys(LinuxArgc);check(5);
 arg(1);sys(LinuxGetenv);check(0,Ne);
 for(int i=2;i<=3;i++){arg(i);sys(LinuxGetenv);check(0);}
 push(1);arg(1);sys(LinuxGetenv);push(4);sys(SYS_write,3);check(4);
 push(1);sys(LinuxEnvp);op(Field,0);push(8);sys(SYS_write,3);check(8);
 push(U(-100));arg(4);push(0);push(0);sys(SYS_openat,4);op(Store,0);
 op(Load,0);check(0,Ge);
 push(0);push(4096);push(3);push(0x22);push(U(-1));push(0);
 sys(SYS_mmap,6);op(Store,1);
 f.nl=2;f.locals=managed<Local>(2);f.locals[0].reg=3;f.locals[1].reg=12;
 op(Load,1);check(0,'>');
 op(Load,0);op(Load,1);push(4);sys(SYS_read,3);check(4);
 push(1);op(Load,1);push(4);sys(SYS_write,3);check(4);
 op(Load,0);sys(SYS_close,1);check(0);
 op(Load,0);sys(SYS_close,1);check(U(-9));
 push(1);op(Load,1);sys(SYS_clock_gettime,2);check(0);
 op(Load,1);push(4096);sys(SYS_munmap,2);check(0);
 push(0);sys(SYS_brk,1);check(0,'>');
 op(Not);sys(SYS_exit,1);
 generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);
 const char*exe="build/linux_codegen.elf";
 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));assert(!fclose(out));
 assert(!chmod(exe,0700));
 int fd[2];assert(!pipe(fd));pid_t child=fork();assert(child>=0);
 if(!child){
   close(fd[0]);dup2(fd[1],1);close(fd[1]);
   const char*env[]={"KEYPAD=miss","KEY=pass",nullptr};
   execle(exe,exe,"KEY","KE","KEY=p",exe,nullptr,env);_exit(127);
 }
 close(fd[1]);char data[32];int n=0;
 while(n<32){int k=read(fd[0],data+n,32-n);assert(k>=0);if(!k)break;n+=k;}
 int rc;assert(waitpid(child,&rc,0)==child&&rc==0);
 assert(n==16&&!memcmp(data,"passKEY=pass\177ELF",16));
}
