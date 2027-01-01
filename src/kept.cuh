#pragma once
#include "references.cuh"
#include "reach.cuh"
#include "thread.cuh"
// The library a server keeps: std, compiled once at start. A program then compiles only its own
// items, follows what they use, and gets the code of those alone. An item of the library that does
// not compile keeps its error, which is reported where a program uses it, directly or not.
struct Library{
 int items=0; // 0 without a library
 ReachGraph graph{};
 U*errors=nullptr,*blocked=nullptr; // per item: its own error, and one it uses or has
};
inline Library library;
KERNEL void countReferences(Job g,int*total){
 INDEX;if(i>=g.r->nf||!g.d[i].hasBody()||g.d[i].failure)return;
 int n=0;for(int j=0;j<g.f[i].no;j++){Op u=g.f[i].ir[j];n+=externalRef(u.op);
 if(u.op==Address&&u.val)g.d[i].flags|=WorkerBinding;}
 if(n)atomicAdd(total,n);}
KERNEL void takeErrors(Job g,U*errors){INDEX;if(i<g.r->nf)errors[i]=g.d[i].failure;}
// Later lookups of a method of a built-in type skip functions that cannot be used.
KERNEL void giveErrors(Job g,const U*blocked){INDEX;if(i<g.r->nf)g.d[i].failure=blocked[i];}
// Runs once, after the library is lowered. nt and nf are its token and item counts.
inline void linkLibrary(Job g,int nt,int nf){
 static Buffer spans,edges,used,errors,blocked;
 Buffer uses,refs,places;
 int*total=used.get<int>(2),blocks=(nf+63)/64,n=0;
 GPU(cudaMemset(total,0,2*sizeof(int)));
 countReferences<<<blocks,64>>>(g,total);
 GPU(cudaMemcpy(&n,total,sizeof n,cudaMemcpyDeviceToHost));
 library.graph={spans.get<int2>(nf),edges.get<int>(n+1),total+1,n+1};
 library.errors=errors.get<U>(nf);library.blocked=blocked.get<U>(nf);
 takeErrors<<<blocks,64>>>(g,library.errors);
 GPU(cudaMemset(total,0,2*sizeof(int)));
 ReachChecks checks{uses.get<int2>(nf),refs.get<int>(nt),library.errors};
 refer<<<blocks,64>>>(g,nf,uses.get<int2>(nf),refs.get<int>(nt),places.get<int>(nt),total,nt);
 cacheReferences<<<nf,64>>>(g,nf,library.graph,checks);
 buildFailureMap(g,nf,library.graph,checks,nt,library.blocked);
 giveErrors<<<blocks,64>>>(g,library.blocked);
 GPU(cudaDeviceSynchronize());
 for(Buffer*b:{&uses,&refs,&places})GPU(cudaFree(b->data));
 library.items=nf;}
// Marks what the count items of a request use, and writes the program from that.
inline ReachList publishUsed(Job g,int count,int tokens,bool checking=false){
 static Buffer spans,refs,places,ids,seen,used;
 int base=library.items,nf=base+count,words=(nf+31)/32;
 int*zero=used.get<int>(3);unsigned*bits=seen.get<unsigned>(words);
 GPU(cudaMemset(zero,0,3*sizeof(int)));GPU(cudaMemset(bits,0,words*sizeof(unsigned)));
 int2*own=spans.get<int2>(count)-base;int*to=refs.get<int>(tokens),*at=places.get<int>(tokens);
 ReachChecks checks{own,to,library.errors,at,library.blocked};
 ReachList list{ids.get<int>(nf),zero+1,bits};
 refer<<<(count+63)/64,64>>>(g,base,own,to,at,zero,tokens);
 seedReferences<<<count,64>>>(g,base,list,checks);
 followReferences<<<1,256>>>(g,base,library.graph,list,checks);
 profile.mark("reach");
 if(checking)return list; // Include transitive library errors even without emitting an executable.
 generateReached<<<1024,64>>>(g,list.ids,list.count);
 profile.mark("generate");
 layoutReached<<<1,256>>>(g,list.ids,list.count);
 profile.mark("layout");
 publishReached<<<1024,64>>>(g,list.ids,list.count);
 profile.mark("publish");
 return list;}

// Called only after the normal report download confirms a reached binding.
// The zeroed word following the list count holds the validated entry ID + 1.
inline void publishWorker(Job g,ReachList list,Report&r,bool checking){
 static Buffer queue,visited;
 unsigned char*worker=visited.get<unsigned char>(r.nf);
 int*entry=list.count+1;
 selectWorker<<<1,1>>>(g,list,entry,queue.get<int>(r.nf),worker);
 if(!checking)finishWorker<<<1,1>>>(g,list,entry,worker);
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}
