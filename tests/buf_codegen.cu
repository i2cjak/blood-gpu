// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/buf_codegen.cu -o build/buf_codegen
// flock .local/gpu.lock build/buf_codegen
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include <cassert>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
template<class T> T* managed(int n=1){
 T*p;GPU(cudaMallocManaged(&p,sizeof(T)*n));memset(p,0,sizeof(T)*n);return p;
}
int main(){
 Job g{};g.r=managed<Report>();g.r->nf=1;g.d=managed<Decl>();g.d->tag=Fn;g.d->owner=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.ir=managed<Op>(1024);f.pc=managed<int>(1025);
 f.nl=2;f.locals=managed<Local>(2);f.locals[0].reg=3;f.locals[1].reg=12;
 auto op=[&](int code,int a=0,U v=0){assert(f.no<1024);f.ir[f.no++]={code,a,v};};
 auto push=[&](U value){op(Push,0,value);};
 auto buf=[&](int kind){op(BufOp,kind);};
 auto check=[&](U x){push(x);op(Eq,U64);op('*',U64);};
 auto run=[&](const char*expected="",bool trap=false){
   op(Not);op(Ret);
   generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
   GPU(cudaDeviceSynchronize());assert(!g.r->error);
   char name[]="build/buf-XXXXXX";int fd=mkstemp(name);assert(fd>=0);
   assert(write(fd,g.out,g.r->bytes)==g.r->bytes);assert(!fchmod(fd,0700));assert(!close(fd));
   int io[2];assert(!pipe(io));pid_t child=fork();assert(child>=0);
   if(!child){close(io[0]);dup2(io[1],1);dup2(io[1],2);close(io[1]);execl(name,name,nullptr);_exit(127);}
   close(io[1]);char msg[128]={};int n=0;
   while(n<127){int k=read(io[0],msg+n,127-n);assert(k>=0);if(!k)break;n+=k;}
   close(io[0]);int rc;assert(waitpid(child,&rc,0)==child);
   if(!WIFEXITED(rc)||WEXITSTATUS(rc)!=(trap?101:0)||strcmp(msg,expected)){
     fprintf(stderr,"%s failed rc=%d got '%s' expected '%s'\n",name,rc,msg,expected);exit(1);}
   unlink(name);f.no=0;
 };
 push(1);buf(BufNew);op(Store);
 for(int i=0;i<35;i++){op(Load);push(i);buf(BufPush);op(Drop);}
 op(Load);buf(BufLen);check(35);
 op(Load);buf(BufPop);check(34);
 op(Load);push(34);push(120);buf(BufGrow);op(Drop);
 op(Load);buf(BufLen);check(34);
 op(Load);push(1);push(34);buf(BufSlice);op(Store,1);
 op(Load,1);push(0);push(32);buf(BufSwap);op(Drop);
 op(Load,1);push(2);push(91);buf(BufSet);op(Drop);
 op(Load);push(1);buf(BufGet);check(33);
 op(Load);push(3);buf(BufGet);check(91);
 op(Load);push(33);buf(BufGet);check(1);
 op(Load);push(100);buf(BufTruncate);op(Drop);
 op(Load);buf(BufLen);check(34);
 op(Load);push(2);buf(BufTruncate);op(Drop);
 op(Load);buf(BufLen);check(2);run();
 push(1);push(5);push('a');buf(BufFilled);op(Store);
 op(Load);push(1);push('b');buf(BufSet);op(Drop);
 op(Load);push(5);push(10);buf(BufGrowU8);op(Drop);
 op(Load);buf(BufLen);check(10);
 op(Load);push(2);push(0);push(5);buf(BufCopyWithin);op(Drop);
 op(Load);push(0);op(Load);push(1);push(6);buf(BufCopySlice);op(Drop);
 op(Load);push(6);op(Load);push(4);buf(BufIntoStr);push(0);push(4);buf(BufCopyStr);op(Drop);
 op(Load);push(10);buf(BufIntoStr);op(Write);op(Drop);run("babaaa" "baba");
 push(1);buf(BufNew);push(0);buf(BufIntoStr);op(Write);op(Drop);run();
 push(1);push(3);push(72);buf(BufFilled);op(Store);
 op(Load);buf(BufClone);op(Store,1);
 op(Load,1);push(2);push(42);buf(BufSet);op(Drop);
 op(Load,1);push(2);buf(BufGet);check(42);
 op(Load);push(2);buf(BufGet);check(72);
 op(Load,1);push(7);buf(BufPush);op(Drop);
 op(Load);buf(BufLen);check(3);op(Load,1);buf(BufLen);check(4);run();
 push(1);buf(BufNew);buf(BufClone);buf(BufLen);check(0);run();
 // Inspect the dead descriptor directly: even a fully moved-out prefix
 // releases the capacity. A one-past-end start must trap.
 for(int start:{0,2,4}){
   push(1);push(4);push(91);buf(BufFilled);op(Store);
   op(Load);push(start);buf(BufDropFrom);check(0);
   op(Load);buf(BufLen);check(0);op(Load);op(Field,1);check(0);
   op(Load);op(MemOp,MemBufDataPtr);check(0);run();
 }
 const char*bounds="blood trap: bounds_check\n";
 for(int kind:{BufDropFrom,BufPop,BufGet,BufSet,BufSwap,BufSlice,BufIntoStr,BufCopyWithin}){
   push(1);buf(BufNew);
   if(kind!=BufPop)push(1);
   if(kind==BufSet||kind==BufSwap||kind==BufSlice)push(2);
   if(kind==BufCopyWithin){push(~0ull);push(1);}
   buf(kind);run(bounds,true);
 }
 push(1);push(~0ull);push(0);buf(BufFilled);run("blood trap: heap_exhaustion\n",true);
}
