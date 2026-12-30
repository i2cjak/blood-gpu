// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/x86_numeric.cu -o build/x86_numeric
// Run from the repository root under flock .local/gpu.lock.
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "x86.cuh"
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <cstring>

template<class T> T* managed(int n=1){
 T*p;GPU(cudaMallocManaged(&p,sizeof(T)*n));memset(p,0,sizeof(T)*n);return p;
}
int main(){
 Job g{};g.r=managed<Report>();g.r->nf=2;g.d=managed<Decl>(2);g.f=managed<Function>(2);
 g.room=4096;g.out=managed<unsigned char>(g.room);
 for(int j=0;j<2;j++){
 g.d[j].needs=-1;g.f[j].pc=managed<int>(64);g.f[j].ir=managed<Op>(64);}
 int count=0;
 auto test=[&](std::vector<Op> ops,U result,const char*trap=nullptr,std::vector<Op> helper={{Push},{Ret}}){
 ops.insert(ops.end(),{{Push,0,result},{Ne,U64},{Ret}});
 g.f[0].no=ops.size();g.f[1].no=helper.size();
 memcpy(g.f[0].ir,ops.data(),ops.size()*sizeof(Op));memcpy(g.f[1].ir,helper.data(),helper.size()*sizeof(Op));
 generate<<<2,64>>>(g);layout<<<1,256>>>(g);publish<<<2,64>>>(g);
 GPU(cudaDeviceSynchronize());
 char name[]="build/numeric-XXXXXX";int fd=mkstemp(name);
 if(g.r->error||fd<0||write(fd,g.out,g.r->bytes)!=g.r->bytes||fchmod(fd,0700)||close(fd))exit(2);
 int io[2];if(pipe(io))exit(2);
 pid_t child=fork();if(child<0)exit(2);
 if(!child){close(io[0]);dup2(io[1],2);execl(name,name,nullptr);_exit(127);}
 close(io[1]);char msg[128]={};if(read(io[0],msg,127)<0)exit(2);close(io[0]);
 int rc;if(waitpid(child,&rc,0)<0)exit(2);
 bool failure=trap&&strncmp(trap,"blood failure:",14)==0;
 if(!WIFEXITED(rc)||WEXITSTATUS(rc)!=(failure?1:trap?101:0)||
    (failure?strcmp(msg,trap)!=0:trap?!strstr(msg,trap):*msg!=0)){
 fprintf(stderr,"case %d failed %s rc=%d %s\n",count,name,rc,msg);exit(1);}
 unlink(name);count++;};
 auto push=[](U v){return Op{Push,0,v};};

 for(int ty:std::vector<int>{Byte,Num::U16,Num::U32,U64,Num::I8,Num::I16,Num::I32,I64}){
 int b=ty==Byte||ty==Num::I8?8:ty==Num::U16||ty==Num::I16?16:ty==Num::U32||ty==Num::I32?32:64;
 bool sign=ty==Num::I8||ty==Num::I16||ty==Num::I32||ty==I64;
 U maxv=~0ull>>(64-b+sign),minv=sign?~maxv:0;
 auto intrinsic=[&](Num::Operation op){return Op{Num::Intrinsic,ty,U(op)};};
 test({push(maxv),push(1),intrinsic(Num::WrapAdd)},minv);
 test({push(minv),push(1),intrinsic(Num::WrapSub)},maxv);
 test({push(maxv),push(2),intrinsic(Num::WrapMul)},sign?~1ull:maxv-1);
 test({push(minv),intrinsic(Num::WrapNeg)},minv);
 test({push(1),push(b+1),intrinsic(Num::WrapShl)},2);
 test({push(maxv),push(b),intrinsic(Num::WrapShr)},maxv);
 test({push(1),push(b+1),intrinsic(Num::RotateRight)},sign?minv:1ull<<(b-1));
 test({push(sign?minv:1ull<<(b-1)),push(1),intrinsic(Num::RotateLeft)},1);
 if(!sign){
 test({push(maxv),push(maxv),intrinsic(Num::MulHi)},maxv-1);
 test({push(0),intrinsic(Num::LeadingZeros)},b);
 test({push(0),intrinsic(Num::TrailingZeros)},b);
 test({push(8),intrinsic(Num::LeadingZeros)},b-4);
 test({push(8),intrinsic(Num::TrailingZeros)},3);
 test({push(maxv),intrinsic(Num::Popcount)},b);
 test({push(0),intrinsic(Num::Popcount)},0);
 test({push(1),intrinsic(Num::SwapBytes)},1ull<<(b-8));
 for(int slot=0;slot<2;slot++){
 test({push(maxv),push(0),push(1),intrinsic(Num::CarryingAdd),{Field,slot}},slot?1:0);
 test({push(0),push(0),push(1),intrinsic(Num::BorrowingSub),{Field,slot}},slot?1:maxv);}
 }
 test({push(maxv),push(1),{'+',ty}},0,"integer_overflow");
 test({push(minv),push(1),{'-',ty}},0,"integer_overflow");
 test({push(maxv),push(2),{'*',ty}},0,"integer_overflow");
 test({push(1),push(0),{'/',ty}},0,"division_by_zero");
 test({push(1),push(b),{Num::Shl,ty}},0,"shift_out_of_bounds");
 test({push(maxv),push(1),{Num::Shl,ty}},sign?~1ull:maxv-1);
 test({push(minv),push(b-1),{Num::Shr,ty}},sign?~0ull:0);
 test({push(maxv),{'~',ty}},minv);
 test({push(~0ull),{Convert,I64,U(ty)}},sign?~0ull:maxv);
 if(sign){
 test({push(minv),{Neg,ty}},0,"integer_overflow");
 test({push(minv),push(U(-1)),{'%',ty}},0,"integer_overflow");
 test({push(U(-9)),push(4),{'/',ty}},U(-2));
 test({push(U(-9)),push(4),{'%',ty}},U(-1));}
 }
 for(int t:{Num::F32,Num::F64}){
 U one=t==Num::F32?0x3f800000:0x3ff0000000000000ull,two=t==Num::F32?0x40000000:0x4000000000000000ull;
 U nan=t==Num::F32?0x7fc00000:0x7ff8000000000000ull;
 test({push(one),push(one),{'+',t}},two);
 test({push(one),push(two),{'*',t}},two);
 test({push(two),push(two),{'/',t}},one);
 test({push(two),push(one),{'-',t}},one);
 test({push(one),{Neg,t},{Num::Intrinsic,t,Num::Abs}},one);
 test({push(two),push(two),{'*',t},{Num::Intrinsic,t,Num::Sqrt}},two);
 test({push(one),{Neg,t}},one|(t==Num::F32?1ull<<31:1ull<<63));
 for(int op:std::vector<int>{Eq,Ne,'<','>',Ge,Le}){
 test({push(nan),push(one),{op,t}},op==Ne);
 test({push(one),push(two),{op,t}},op==Ne||op=='<'||op==Le);}
 test({push(nan),{Convert,t,U64}},0);
 test({push(two),{Convert,t,U64}},2);
 test({push(~0ull),{Convert,U64,U(t)}},t==Num::F32?0x5f800000:0x43f0000000000000ull);
 }
 test({push(0x43e8000000000000ull),{Convert,Num::F64,U64}},0xc000000000000000ull);
 test({push(0x7ff0000000000000ull),{Convert,Num::F64,U64}},~0ull);
 test({push(0xfff0000000000000ull),{Convert,Num::F64,Num::I8}},U(-128));
 test({push(0x7ff0000000000000ull),{Convert,Num::F64,Num::I32}},2147483647);
 test({push(7),push(9),{Pack,2},{Copy},{Field,1}},9);
 test({push(7),{Pack,1},push(1),push(0),{SetIndex}},0,"bounds_check");
 test({{Address,1},{Pack,1},{CallSlot,1,0}},42,nullptr,{push(42),{RetOk}});
 test({{Invoke,1},{PushError}},73,nullptr,{push(73),{RetError}});
 // A single forced spill lives at rbp-40, below the saved rbx. Five
 // temporary pushes would overwrite it if the small frame were omitted.
 g.f[0].nl=1;g.f[0].locals=managed<Local>();
 test({push(42),{Store,0},push(1),push(2),push(3),push(4),push(5),{Load,0}},42);
 test({push(7),{Pack,1},{Store,0},{Load,0},push(8),{SetField,0},{Load,0},{Field,0}},8);
 test({push(7),{Pack,1},{Store,0},{Load,0},push(0),push(9),{SetIndex},{Load,0},{Field,0}},9);
 // Cleanup subroutine updates the enclosing frame, preserving a pending value.
 test({{Jump,4},push(7),{Store,0},{RetLocal},push(35),{CallLocal,1},{Load,0},{'+',U64}},42);
 g.s=managed<char>(8);memcpy(g.s,"BadFile",7);
 test({{Bytes,0,7},{Uncaught}},0,"blood failure: BadFile\n");
 printf("%d GPU-generated ELF checks passed\n",count);
}
