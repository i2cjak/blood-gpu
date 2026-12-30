// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc --ptxas-options=-v tests/float_fmt_codegen.cu -o build/float_fmt_codegen
// Run via: bench/gpu.sh check ./build/float_fmt_codegen
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "x86.cuh"
#include <cassert>
#include <cstring>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

static U f64Bits(double x){U b;memcpy(&b,&x,8);return b;}
static U f32Bits(float x){unsigned b;memcpy(&b,&x,4);return (U)b;}

struct Case { bool isF32; U bits; const char* want; };

int main(){
 std::vector<Case> cases = {
  // f64 specials, exact ints, boundaries, subnormals, Dragonbox cases
  {false, 0x0000000000000000ull, "0.0"},
  {false, 0x8000000000000000ull, "-0.0"},
  {false, 0x7ff0000000000000ull, "inf"},
  {false, 0xfff0000000000000ull, "-inf"},
  {false, 0x7ff8000000000000ull, "NaN"},
  {false, 0xfff8000000000001ull, "NaN"},
  {false, f64Bits(1.0), "1.0"},
  {false, f64Bits(-42.0), "-42.0"},
  {false, f64Bits(0.1), "0.1"},
  {false, f64Bits(0.25), "0.25"},
  {false, f64Bits(0.5), "0.5"},
  {false, f64Bits(100.0), "100.0"},
  {false, f64Bits(0.0001), "0.0001"},
  {false, f64Bits(0.00001), "1e-5"},
  {false, f64Bits(1.5e-7), "1.5e-7"},
  {false, f64Bits(1e15), "1000000000000000.0"},
  {false, f64Bits(1e16), "1e16"},
  {false, f64Bits(9007199254740992.0), "9007199254740992.0"},
  {false, 0x0000000000000001ull, "5e-324"},
  {false, 0x8000000000000001ull, "-5e-324"},
  {false, 0x0010000000000000ull, "2.2250738585072014e-308"},
  {false, 0x7fefffffffffffffull, "1.7976931348623157e308"},
  {false, f64Bits(-1.2345678912345678e-101), "-1.2345678912345678e-101"},
  // f32 specials, 0.1f32, subnormals, asymmetric power-of-two intervals
  {true, 0x00000000u, "0.0"},
  {true, 0x80000000u, "-0.0"},
  {true, 0x7f800000u, "inf"},
  {true, 0xff800000u, "-inf"},
  {true, 0x7fc00000u, "NaN"},
  {true, f32Bits(0.1f), "0.1"},
  {true, f32Bits(-3.5f), "-3.5"},
  {true, 0x0f800000u, "1.2621775e-29"},
  {true, 0x8f800000u, "-1.2621775e-29"},
  {true, 0x6b000000u, "1.5474251e26"},
  {true, 0x6c800000u, "1.2379401e27"},
  {true, 0x00000001u, "1e-45"},
  {true, 0x7f7fffffu, "3.4028235e38"},
 };

 Job g{};
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->needs=-1;
 g.f=managed<Function>();g.room=262144;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(2048);f.ir=managed<Op>(2047);
 f.nl=4;f.locals=managed<Local>(4);
 f.locals[0].reg=3;f.locals[1].reg=12;f.locals[2].reg=13;f.locals[3].reg=14;

 char*ds=managed<char>(4);ds[0]='\n';ds[1]=0;g.s=ds;
 auto op=[&](int code,int a=0,U val=0){assert(f.no<2047);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};
 auto check=[&](U x){push(x);op(Eq,U64);op('*',U64);};

 // 4 callee-saved register canaries
 push(0x1122334455667788ull);op(Store,0);
 push(0x99aabbccddeeff00ull);op(Store,1);
 push(0xdeadbeefcafebabeull);op(Store,2);
 push(0x0123456789abcdefull);op(Store,3);

 push(1); // running ok flag (also makes rsp 8-byte shifted on odd/even calls!)
 std::string expected;
 for(size_t i=0;i<cases.size();i++){
  // Alternate extra dummy push to test BOTH 8-byte and 16-byte stack alignments!
  if(i&1)push(0x55);
  push(cases[i].bits);
  op(Show,cases[i].isF32?Num::F32:Num::F64);
  op(Bytes,0,1); // "\n"
  op(Cat);
  op(Write);op(Drop);
  if(i&1)op(Drop);
  expected+=cases[i].want;
  expected+='\n';
 }

 // Verify callee-saved registers untouched
 op(Load,0);check(0x1122334455667788ull);
 op(Load,1);check(0x99aabbccddeeff00ull);
 op(Load,2);check(0xdeadbeefcafebabeull);
 op(Load,3);check(0x0123456789abcdefull);
 op(Not);op(Ret);

 generate<<<1,64>>>(g);
 layout<<<1,256>>>(g);
 publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());
 assert(!g.r->error);
 assert(g.r->bytes==((Header+f.len+7)&~7)+FloatFmtBytes);

 const char*exe="build/float_fmt_codegen.elf";
 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));
 assert(!fclose(out));assert(!chmod(exe,0700));

 int fd[2];assert(!pipe(fd));
 pid_t child=fork();assert(child>=0);
 if(!child){close(fd[0]);dup2(fd[1],1);close(fd[1]);execl(exe,exe,nullptr);_exit(127);}
 close(fd[1]);
 std::string got;char buf[512];
 for(;;){ssize_t k=read(fd[0],buf,sizeof(buf));if(k<=0)break;got.append(buf,k);}
 close(fd[0]);
 int st=0;assert(waitpid(child,&st,0)==child);
 assert(WIFEXITED(st)&&WEXITSTATUS(st)==0);
 if(got!=expected){
  fprintf(stderr,"MISMATCH!\nEXPECTED:\n%s\nGOT:\n%s\n",expected.c_str(),got.c_str());
  return 1;
 }
 printf("PASS float_fmt_codegen: %zu/%zu f64+f32 cases matched upstream Blood byte-for-byte! (blob=%dB, elf=%dB)\n",
        cases.size(),cases.size(),FloatFmtBytes,g.r->bytes);
 // A subsequent integer-only job must emit no formatter or alignment padding.
 f.no=0;push(3);op(Show,U64);op(Drop);push(0);op(Ret);
 generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());
 assert(!g.r->error&&g.r->bytes==Header+f.len);
 return 0;
}
