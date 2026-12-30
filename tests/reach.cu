// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/reach.cu -o build/reach
// bench/gpu.sh time build/reach
#include "common.cuh"
#include "tree.cuh"
#include "arena.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "reach.cuh"
#include <cassert>
#include <cstring>
#ifdef REACH_SPARSE
#include "x86.cuh"
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

template<class T> T* mem(int n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
int main(){
 constexpr int base=20000,nf=base+4,words=(nf+31)/32;
 Job g{};g.r=mem<Report>();g.r->nf=nf;g.r->pos=0x7fffffff;g.r->entry=base;
 g.d=mem<Decl>(nf);g.f=mem<Function>(nf);
 auto*ir=mem<Op>(nf*8);auto*pc=mem<int>(nf*9);
 for(int i=0;i<nf;i++){
   g.d[i].tag=Fn;g.d[i].owner=-1;
   g.f[i].ir=ir+i*8;g.f[i].pc=pc+i*9;
 }
 auto set=[&](int i,std::initializer_list<Op> ops){
   assert(ops.size()<=8);g.f[i].no=ops.size();
   std::copy(ops.begin(),ops.end(),g.f[i].ir);
 };
 g.d[base+1].intrinsic=3;g.d[base+2].tag=Struct;
 ReachGraph graph{mem<int2>(base),mem<int>(8*base),mem<int>(),8*base};
 ReachList list{mem<int>(nf),mem<int>(),mem<unsigned>(words)};
 auto*spans=mem<int2>(nf);auto*refs=mem<int>(8);auto*errors=mem<U>(base);
 ReachChecks checks{spans,refs,errors};
 auto cache=[&](){
   *graph.used=0;cacheReferences<<<base,64>>>(g,base,graph,checks);
   GPU(cudaDeviceSynchronize());
 };
 auto mark=[&](){
   GPU(cudaMemsetAsync(list.seen,0,4*words));GPU(cudaMemsetAsync(list.count,0,4));
   seedReferences<<<nf-base,64>>>(g,base,list,checks);
   followReferences<<<1,256>>>(g,base,graph,list,checks);
 };
 auto expect=[&](std::initializer_list<int> ids){
   mark();GPU(cudaDeviceSynchronize());assert(!g.r->error);
   assert(*list.count==ids.size()&&std::equal(ids.begin(),ids.end(),list.ids));
 };
 auto reset=[&](){g.r->error=0;g.r->pos=0x7fffffff;g.r->grid=0;};
 g.d[7].tag=Layer;g.d[7].ops=2;
 g.d[20].tag=Impl;g.d[20].ops=2;g.d[21].slot=1;
 g.d[99].tag=Const;
 set(2,{{Invoke,7},{Address,99},{ImplTable,20,2},{Invoke,7},{CodeAddr,56}});
 set(7,{{Address,8}});set(8,{{Invoke,2}});set(22,{{Invoke,19999}});
 set(base,{{Invoke,2},{Invoke,base+3},{Address,7},{Invoke,2}});
 errors[55]=U(40)<<32|4;errors[56]=U(10)<<32|10;
 cache();assert(*graph.used==7);
 expect({2,7,8,9,21,22,99,19999,base,base+3});
 // A new request cannot inherit the previous frontier.
 set(base,{{ImplTable,20,2}});expect({21,22,19999,base,base+3});
 set(base,{});expect({base,base+3});
 refs[0]=55;refs[1]=56;spans[22]={0,2};
 set(base,{{Invoke,2}});mark();GPU(cudaDeviceSynchronize());
 assert(g.r->error==10&&g.r->pos==10);reset();
 spans[22]={};spans[base+2]={0,1};mark();GPU(cudaDeviceSynchronize());
 assert(g.r->error==4&&g.r->pos==40);reset();spans[base+2]={};
 set(base,{{Address,55}});mark();GPU(cudaDeviceSynchronize());
 assert(g.r->error==4&&g.r->pos==40);reset();
 // A failed type behind a cycle poisons its dependents, including a
 // method, the impl owning it and a function using that dictionary.
 auto*pos=mem<int>(8);pos[4]=321;
 refs[0]=44;refs[1]=43;refs[2]=55;refs[3]=43;refs[4]=43;
 spans[43]={0,1};spans[44]={1,2};spans[22]={3,1};
 g.d[43].tag=g.d[44].tag=Struct;
 // Both errors are reachable: the smaller packed key wins regardless of
 // graph distance and encounter order.
 refs[5]=56;refs[6]=44;spans[43]={5,2};
 auto*blocked=mem<U>(base);
 buildFailureMap(g,base,graph,checks,8,blocked);
 GPU(cudaDeviceSynchronize());
 for(int id:{43,44,22,20,2,8,7})assert(blocked[id]==errors[56]);
 assert(!g.r->error&&!blocked[99]);
 checks.positions=pos;checks.blocked=blocked;spans[base]={4,1};
 set(base,{});mark();GPU(cudaDeviceSynchronize());
 assert(g.r->error==10&&g.r->pos==321);reset();
 spans[base]={};set(base,{{Invoke,99}});expect({99,base,base+3});
 set(base,{{Invoke,2}});mark();GPU(cudaDeviceSynchronize());
 assert(g.r->error==10);reset();
 checks.positions=nullptr;checks.blocked=nullptr;spans[43]=spans[44]=spans[22]={};
 g.d[43].tag=g.d[44].tag=Fn;
 graph.capacity=1;cache();assert(g.r->error==8);reset();graph.capacity=8*base;
 g.d[7].tag=g.d[20].tag=g.d[99].tag=Fn;
 for(int i=0;i<base;i++)g.f[i].no=0;
 set(1,{{Push,0,41},{Ret}});set(9,{{Invoke,1},{Push,0,1},{'+',U64},{Ret}});
 set(base,{{Invoke,9},{Ret}});set(base+3,{{Push},{Ret}});
 cache();expect({1,9,base,base+3});
#ifdef REACH_SPARSE
 g.room=2<<20;g.out=mem<unsigned char>(g.room);
 auto run=[&](){
   GPU(cudaDeviceSynchronize());assert(!g.r->error);
   char name[]="build/reach-XXXXXX";int fd=mkstemp(name);assert(fd>=0);
   assert(write(fd,g.out,g.r->bytes)==g.r->bytes);assert(!fchmod(fd,0700));assert(!close(fd));
   pid_t child=fork();assert(child>=0);
   if(!child){execl(name,name,nullptr);_exit(127);}
   int rc;assert(waitpid(child,&rc,0)==child);unlink(name);
   assert(WIFEXITED(rc)&&WEXITSTATUS(rc)==42);return g.r->bytes;
 };
 generate<<<nf,64>>>(g);layout<<<1,256>>>(g);publish<<<nf,64>>>(g);int direct=run();
 generateReached<<<4,64>>>(g,list.ids,list.count);
 layoutReached<<<1,256>>>(g,list.ids,list.count);
 publishReached<<<4,64>>>(g,list.ids,list.count);
 int compact=run();assert(compact<direct);printf("ELF direct %d sparse %d, both exit 42\n",direct,compact);
#endif
 // Timing excludes cache creation. Four-way tree, one cycle per leaf.
 errors[55]=errors[56]=0;set(base,{{Invoke,0}});
 cudaEvent_t begin,end;GPU(cudaEventCreate(&begin));GPU(cudaEventCreate(&end));
 for(int count:{10,500,2500}){
   for(int i=0;i<count;i++){
     Function&f=g.f[i];f.no=0;
     for(int j=4*i+1;j<=4*i+4&&j<count;j++)f.ir[f.no++]={Invoke,j};
     if(!f.no)f.ir[f.no++]={Address,0};
   }
   cache();mark();GPU(cudaDeviceSynchronize());
   assert(!g.r->error&&*list.count==count+2);
   for(int i=0;i<count;i++)assert(list.ids[i]==i);
   for(int i=0;i<4;i++)mark();
   GPU(cudaEventRecord(begin));for(int i=0;i<100;i++)mark();GPU(cudaEventRecord(end));
   GPU(cudaEventSynchronize(end));float ms;GPU(cudaEventElapsedTime(&ms,begin,end));
   printf("%d cached nodes reached, reset + seed + follow + sort %.2f us\n",count,10*ms);
 }
}
