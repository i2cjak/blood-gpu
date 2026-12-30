// nvcc -std=c++17 -O2 -arch=sm_120 -Isrc tests/warp_regions.cu -o build/warp_regions
// bench/gpu.sh time build/warp_regions
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "warp_allocate.cuh"
#include <cassert>
#include <cstring>
#include <random>

template<class T> T* managed(int n){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
int main(){
 constexpr int Cases=4096,Capacity=320,Slots=48;
 Job g{};g.r=managed<Report>(1);g.r->nf=Cases;
 g.d=managed<Decl>(Cases);g.f=managed<Function>(2*Cases);
 auto*ops=managed<Op>(Capacity*2*Cases);
 auto*locals=managed<Local>(Slots*2*Cases);
 std::mt19937 rand(12643);
 for(int i=0;i<Cases;i++){
   auto&d=g.d[i];d.tag=i%13?Fn:Const;d.region=i%5?RegionClean|(i%4):RegionNone;
   auto&f=g.f[i];f.ir=ops+i*Capacity;f.locals=locals+i*Slots;
   f.nl=Slots-1;f.names=f.nl+(i%7!=0);
   for(int k=0;k<f.nl;k++)f.locals[k]={k,k%3?U64:Str,k%7?0:Pinned,0,0};
   auto emit=[&](int op,int a=0,U val=0){assert(f.no<Capacity);f.ir[f.no++]={op,a,val};};
   int stack[24],depth=0;
   auto open=[&](){
     stack[depth]=f.no;emit(HeapMark,depth,depth+1);depth++;f.mark=1;
   };
   auto close=[&](){
     --depth;emit(HeapReset,depth);emit(Jump,stack[depth]+1);
   };
   // Walk through all 32 positions in a tile, including nested loops
   // beyond the maximum depth for which the scalar pass keeps state.
   for(int j=0;j<i%32;j++)emit(Push);
   for(int j=0;j<(i/32)%21;j++)open();
   int end=f.no+rand()%181;
   while(f.no<end){
     int k=rand()%Slots;
     switch(rand()%15){
     case 0:if(depth<24)open();break;
     case 1:if(depth)close();break;
     case 2:emit(Invoke,rand()%Cases);break;
     case 3:emit(StoreInd,k%2?U64:Str);break;
     case 4:emit(Pack);break;
     case 5:emit(BufOp,k%2?BufGet:BufPush);break;
     case 6:emit(Load,k%f.nl);break;
     case 7:emit(Store,k%f.nl);break;
     case 8:emit(CallSlot);break;
     default:emit(Push);break;
     }
   }
   while(depth)close();
   auto&other=g.f[i+Cases];other=f;
   other.ir=f.ir+Capacity*Cases;other.locals=f.locals+Slots*Cases;
   memcpy(other.ir,f.ir,f.no*sizeof(Op));memcpy(other.locals,f.locals,Slots*sizeof(Local));
 }
 Job warp=g;warp.f+=Cases;
 allocate<<<Cases/64,64>>>(g,Everyone);allocateWarp<<<Cases,32>>>(warp,Everyone);
 GPU(cudaDeviceSynchronize());
 for(int i=0;i<Cases;i++){
   auto&a=g.f[i];auto&b=warp.f[i];
   if(a.mark!=b.mark||a.nl!=b.nl||memcmp(a.ir,b.ir,a.no*sizeof(Op))||
      memcmp(a.locals,b.locals,a.nl*sizeof(Local))){
     fprintf(stderr,"allocator mismatch case %d: mark %d/%d locals %d/%d\n",i,a.mark,b.mark,a.nl,b.nl);
     for(int k=0;k<a.nl;k++)if(memcmp(a.locals+k,b.locals+k,sizeof(Local)))
       fprintf(stderr,"local %d weight %d/%d reg %d/%d\n",k,a.locals[k].weight,b.locals[k].weight,a.locals[k].reg,b.locals[k].reg);
     for(int j=0;j<a.no;j++)if(a.ir[j].op!=b.ir[j].op)
       fprintf(stderr,"pc %d depth %d op %d/%d\n",j,a.ir[j].a,a.ir[j].op,b.ir[j].op);
     return 1;
   }
 }
 printf("%d scalar/warp comparisons passed (nested markers, locals and registers)\n",Cases);
}
