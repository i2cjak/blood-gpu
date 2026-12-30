// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/layout_codegen.cu -o build/layout_codegen
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include <cassert>
#include <cstring>

template<class T> T* managed(int n){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
int main(){
 constexpr int Max=4099;
 Job g{};
 g.r=managed<Report>(1);g.d=managed<Decl>(Max);g.f=managed<Function>(Max);
 g.room=Max*64;g.out=managed<unsigned char>(g.room);
 int*pc=managed<int>(3*Max);
 Op*ops=managed<Op>(2*Max);
 for(int n:{1,2,3,4,255,256,257,1023,1024,1025,2048,Max}){
   *g.r={};g.r->nf=n;
   memset(g.out,0xa5,g.room);
   for(int i=0;i<n;i++){
     g.d[i].tag=i%5==1?Struct:i%7==2?Layer:Fn;
     g.d[i].owner=-1;
     g.d[i].intrinsic=i%11==4&&g.d[i].tag==Fn?1:0;
     auto&f=g.f[i];f={};f.pc=pc+3*i;f.ir=ops+2*i;f.no=2;
     f.ir[0]={Push,0,i%3?U(i):U(i)<<32};f.ir[1]={Ret};
   }
   generate<<<n,64>>>(g);layout<<<1,256>>>(g);publish<<<n,64>>>(g);
   GPU(cudaDeviceSynchronize());assert(!g.r->error);
   int pos=Header;
   for(int i=0;i<n;i++){
     auto&f=g.f[i];
     if(g.d[i].tag==Struct||g.d[i].intrinsic){assert(!f.start);continue;}
     assert(f.start==pos&&f.pc[2]==f.len&&g.out[pos]==0x55);
     pos+=f.len;assert(g.out[pos-1]==0xc3);
   }
   assert(g.r->bytes==pos&&g.out[pos]==0xa5);
   auto e=reinterpret_cast<Elf64_Ehdr*>(g.out);
   assert(!memcmp(e->e_ident,ELFMAG,SELFMAG));
   assert(reinterpret_cast<Elf64_Phdr*>(e+1)->p_filesz==U(pos));
 }
 // An undersized scratch area must fail before any writes.
 *g.r={};g.r->nf=Max;g.room=4*Max-1;
 memset(g.out,0xa5,Max*64);
 generate<<<Max,64>>>(g);layout<<<1,256>>>(g);publish<<<Max,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(g.r->error==8);
 for(int i=0;i<Max*64;i++)assert(g.out[i]==0xa5);
 puts("layout boundaries and capacity passed");
}
