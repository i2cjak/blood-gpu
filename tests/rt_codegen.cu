// nvcc -arch=sm_120 -std=c++17 -Isrc tests/rt_codegen.cu -o build/rt_codegen
// Run build/rt_codegen from the repository root under the GPU lock.
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "x86.cuh"
#include <cassert>
#include <cstring>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

int main(){
 const char*pool="hello_worldhello_worldhellworlddiffbuild/rt_tmp.txtpayload_ok!BLOOD_KEYMISS_KEYerr_msgababcac\x7f\x80";
 Job g{};
 g.s=managed<char>(strlen(pool)+1);strcpy(g.s,pool);
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->needs=-1;
 g.f=managed<Function>();g.room=65536;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(512);f.ir=managed<Op>(511);
 f.nl=3;f.locals=managed<Local>(3);
 f.locals[0].reg=3;f.locals[1].reg=12;f.locals[2].reg=13;
 auto op=[&](int code,int a=0,U val=0){assert(f.no<511);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};
 auto strLit=[&](const char*sub){
  const char*p=strstr(pool,sub);assert(p);
  op(Bytes,int(p-pool),strlen(sub));
 };
 auto rt=[&](int kind){op(RtOp,kind,0);};
 // Accumulate boolean ok flag in local 0 (start = 1).
 auto assertEq=[&](U expected){
  push(expected);op(Eq,U64);op(Load,0);op('*',U64);op(Store,0);
 };

 push(1);op(Store,0);

 // 1. RtStrEq / RtStrNe
 strLit("hello_world");strLit("hello_world");rt(RtStrEq);assertEq(1);
 strLit("hello_world");strLit("diff");rt(RtStrEq);assertEq(0);
 strLit("hello_world");strLit("diff");rt(RtStrNe);assertEq(1);

 // 2. RtStrByte
 strLit("hello_world");push(6);rt(RtStrByte);assertEq('w');

 // 3. RtStrSlice
 strLit("hello_world");push(6);push(11);rt(RtStrSlice);
 strLit("world");rt(RtStrEq);assertEq(1);

 // 4. RtStrStartsWith / RtStrEndsWith
 strLit("hello_world");strLit("hell");rt(RtStrStartsWith);assertEq(1);
 strLit("hello_world");strLit("world");rt(RtStrStartsWith);assertEq(0);
 strLit("hello_world");strLit("world");rt(RtStrEndsWith);assertEq(1);
 strLit("hello_world");strLit("hell");rt(RtStrEndsWith);assertEq(0);

 // 5. RtFsWrite, RtFsExists, RtFsReadText
 strLit("build/rt_tmp.txt");strLit("payload_ok!");rt(RtFsWrite);op(Drop);
 strLit("build/rt_tmp.txt");rt(RtFsExists);assertEq(1);
 strLit("build/rt_tmp.txt");rt(RtFsReadText);
 strLit("payload_ok!");rt(RtStrEq);assertEq(1);

 // Empty paths must fail with ENOENT and preserve the raw error word.
 strLit("");rt(RtFsReadText);op(PushError);assertEq(U(-2));assertEq(0);
 strLit("");strLit("world");rt(RtFsWrite);op(PushError);assertEq(U(-2));assertEq(0);
 push(~0ull);rt(RtReadAllFd);op(PushError);assertEq(U(-9));assertEq(0);
 strLit("world");rt(RtStrToCstr);rt(RtStrFromCstr);strLit("world");rt(RtStrEq);assertEq(1);

 // 6. RtClockMonoNs (monotonic non-zero)
 rt(RtClockMonoNs);op(Store,1);
 rt(RtClockMonoNs);op(Load,1);op(Ge,U64);assertEq(1);
 op(Load,1);push(0);op('>',U64);assertEq(1);

 // 7. RtEnvArg (idx 0 -> "arg0", idx 5 -> 0)
 push(0);rt(RtEnvArg);op(Store,2);
 op(Load,2);strLit("world");rt(RtStrEq);assertEq(1);
 push(5);rt(RtEnvArg);assertEq(0);
 push(~0ull);rt(RtEnvArg);assertEq(0);

 // 8. RtEnvVar (BLOOD_KEY -> "payload_ok!", MISS_KEY -> 0)
 strLit("BLOOD_KEY");rt(RtEnvVar);strLit("payload_ok!");rt(RtStrEq);assertEq(1);
 strLit("MISS_KEY");rt(RtEnvVar);assertEq(0);

 // 9. RtWriteErr -> stderr "err_msg"
 strLit("err_msg");rt(RtWriteErr);op(Drop);

 // 10. RtStrCmp (0=less, 1=equal, 2=greater; unsigned bytes, shorter first)
 strLit("");strLit("");rt(RtStrCmp);assertEq(1);
 strLit("");strLit("ab");rt(RtStrCmp);assertEq(0);
 strLit("ab");strLit("");rt(RtStrCmp);assertEq(2);
 strLit("ab");strLit("ab");rt(RtStrCmp);assertEq(1);
 strLit("ab");strLit("abc");rt(RtStrCmp);assertEq(0);
 strLit("abc");strLit("ab");rt(RtStrCmp);assertEq(2);
 strLit("ab");strLit("ac");rt(RtStrCmp);assertEq(0);
 strLit("ac");strLit("ab");rt(RtStrCmp);assertEq(2);
 strLit("\x7f");strLit("\x80");rt(RtStrCmp);assertEq(0);
 strLit("\x80");strLit("\x7f");rt(RtStrCmp);assertEq(2);

 // Exit with (1 - ok): 0 means all checks passed!
 push(1);op(Load,0);op('-',U64);op(Ret);

 generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);

 const char*exe="build/rt_codegen.elf";
 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));assert(!fclose(out));
 assert(!chmod(exe,0700));

 int errpipe[2];assert(!pipe(errpipe));
 pid_t child=fork();assert(child>=0);
 if(!child){
  close(errpipe[0]);dup2(errpipe[1],2);close(errpipe[1]);
  const char*env[]={"BLOOD_KEY=payload_ok!","OTHER=1",nullptr};
  execle(exe,exe,"world",nullptr,env);_exit(127);
 }
 close(errpipe[1]);
 char buf[64]={};int n=read(errpipe[0],buf,sizeof(buf)-1);
 close(errpipe[0]);
 int st=0;assert(waitpid(child,&st,0)==child);
 assert(WIFEXITED(st)&&WEXITSTATUS(st)==0);
 assert(n==7&&!memcmp(buf,"err_msg",7));
 unlink("build/rt_tmp.txt");
 printf("rt_codegen PASS (all 17 runtime checks + stderr verified, ELF %d bytes)\n",g.r->bytes);
 return 0;
}
