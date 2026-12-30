// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/sparse_codegen.cu -o build/sparse_codegen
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
#include <algorithm>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

void execute(Job g,int expected){
 char name[]="build/reached-XXXXXX";
 int fd=mkstemp(name);assert(fd>=0);
 assert(write(fd,g.out,g.r->bytes)==g.r->bytes);
 assert(fchmod(fd,0700)==0);close(fd);
 pid_t pid=fork();assert(pid>=0);
 if(!pid){execl(name,name,(char*)nullptr);_exit(127);}
 int result;assert(waitpid(pid,&result,0)==pid);unlink(name);
 assert(WIFEXITED(result)&&WEXITSTATUS(result)==expected);
}
void reached(Job g,int*ids,int*count,int blocks){
 generateReached<<<blocks,64>>>(g,ids,count);
 layoutReached<<<1,256>>>(g,ids,count);
 publishReached<<<blocks,64>>>(g,ids,count);
}
int main(){
 constexpr int N=20000,entry=N-1;
 Job g{};
 g.r=managed<Report>(1);g.d=managed<Decl>(N);g.f=managed<Function>(N);
 g.room=N*64;g.out=managed<unsigned char>(g.room);
 int*pc=managed<int>(4*N),*ids=managed<int>(N);
 int*count;GPU(cudaMalloc(&count,sizeof(int)));
 Op*ops=managed<Op>(3*N);
 for(int i=0;i<N;i++){
   g.d[i].tag=Fn;g.d[i].owner=-1;
   auto&f=g.f[i];f.pc=pc+4*i;f.ir=ops+3*i;f.no=2;
   f.ir[0]={Push,0,U(i)};f.ir[1]={Ret};
 }
 auto reset=[&](){*g.r={};g.r->nf=N;g.r->entry=entry;};
 reset();
 auto&mainFn=g.f[entry];mainFn.ir[0]={Invoke,13001};
 auto&helper=g.f[13001];helper.no=3;
 helper.ir[0]={Address,42};helper.ir[1]={Dispatch,0};helper.ir[2]={Ret};
 generate<<<N,64>>>(g);layout<<<1,256>>>(g);publish<<<N,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);execute(g,42);
 // Inject an inconsistent boundary without changing the allocated ELF size.
 helper.pc[1]++;publish<<<N,64>>>(g);GPU(cudaDeviceSynchronize());
 assert(g.r->error==InvalidCodeOffset);
 for(int i=0;i<N;i++)g.f[i].start=-1;
 int n=3;ids[0]=42;ids[1]=13001;ids[2]=entry;
 GPU(cudaMemcpy(count,&n,sizeof n,cudaMemcpyHostToDevice));
 std::vector<unsigned char> image;
 g.room=4096;
 for(int blocks:{1,2,256}){
   reset();memset(g.out,0xa5,g.room);
   reached(g,ids,count,blocks);GPU(cudaDeviceSynchronize());
   assert(!g.r->error&&g.r->bytes<g.room);
   for(int i=0;i<N;i++)assert((g.f[i].start>=Header)==(i==42||i==13001||i==entry));
   std::vector<unsigned char> now(g.out,g.out+g.r->bytes);
   if(!image.empty())assert(image==now);
   image=now;execute(g,42);
 }
 helper.pc[1]++;publishReached<<<1,64>>>(g,ids,count);GPU(cudaDeviceSynchronize());
 assert(g.r->error==InvalidCodeOffset);
 reset();ids[1]=42;reached(g,ids,count,1);GPU(cudaDeviceSynchronize());assert(g.r->error==8);
 reset();ids[1]=13001;g.room=11;reached(g,ids,count,1);GPU(cudaDeviceSynchronize());assert(g.r->error==8);
 puts("direct and sparse calls, determinism, inactive ids and capacity passed");

 // Synthetic two-op bodies isolate publication. Alternate launch policies
 // and include count transfer and synchronization in the readback sample.
 reset();g.room=N*64;mainFn.ir[0]={Push,0,7};helper.no=2;
 helper.ir[0]={Push,0,0};helper.ir[1]={Ret};
 cudaEvent_t begin,end;GPU(cudaEventCreate(&begin));GPU(cudaEventCreate(&end));
 int*readback;GPU(cudaMallocHost(&readback,sizeof(int)));
 constexpr int grids[]={0,256,512,1024,N};
 using Clock=std::chrono::steady_clock;
 for(int size:{10,500,2500}){
   for(int j=0;j<size;j++)ids[j]=(j+1)*N/size-1;
   GPU(cudaMemcpy(count,&size,sizeof size,cudaMemcpyHostToDevice));
   std::vector<float> device[5],wall[5];
   for(int round=0;round<90;round++)for(int k=0;k<5;k++){
     int policy=(round+k)%5,blocks=grids[policy];
     auto start=Clock::now();
     GPU(cudaEventRecord(begin));
     if(!blocks){
       GPU(cudaMemcpy(readback,count,sizeof(int),cudaMemcpyDeviceToHost));
       blocks=*readback;
     }
     reached(g,ids,count,blocks);
     GPU(cudaEventRecord(end));GPU(cudaEventSynchronize(end));
     float us=std::chrono::duration<float,std::micro>(Clock::now()-start).count();
     float ms;GPU(cudaEventElapsedTime(&ms,begin,end));
     if(round>=10){device[policy].push_back(ms*1000);wall[policy].push_back(us);}
   }
   assert(!g.r->error);execute(g,7);
   int pos=Header;
   for(int j=0;j<size;j++){
     auto&f=g.f[ids[j]];assert(f.start==pos);pos+=f.len;
   }
   assert(g.r->bytes==pos);
   for(int k=0;k<5;k++){
     auto median=[](auto&v){std::sort(v.begin(),v.end());return v[v.size()/2];};
     printf("%4d reached grid %5d (0=readback) CUDA events %.2f us wall %.2f us\n",
            size,grids[k],median(device[k]),median(wall[k]));
   }
 }
}
