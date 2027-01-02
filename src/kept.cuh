#pragma once
#include "references.cuh"
#include "reach.cuh"
#include "thread.cuh"
#include "counter.cuh"
#include "wipe.cuh"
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
 // TaskRuntime::enter returns a token, not a source ScopeFrame. Even
 // on_exit aliases its address. Native bodies have no parsed members.
 Function&h=g.f[i];
 if(g.d[i].tag==Fn)for(int j=1;j<=h.nn;j++){
 Node v=h.tree[j];if(v.op!=Member||v.a<=0||v.a>h.nn)continue;
 int ty=h.tree[v.a].ty;
 if(ty<Named||ty>=Open||ty-Named>=g.r->nf)continue;
 Decl&record=g.d[ty-Named];
 if(record.tag==Struct&&record.space==StdTasksSpace&&g.eq(record.name,"ScopeFrame")){
 g.d[i].failure=(U(g.t[v.pos].pos)<<32)|5;return;}}
 int n=0;for(int j=0;j<g.f[i].no;j++){Op u=g.f[i].ir[j];n+=externalRef(u.op);
 if(u.op==Address&&u.val)g.d[i].flags|=WorkerBinding;
 if(u.op==MemOp&&u.a==MemHeapCount)g.d[i].flags|=ReadsHeap;}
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
 ReachChecks checks{uses.get<int2>(nf),refs.get<int>(2*nt),library.errors};
 // No item of the library comes from a derive, see listBorrowed(). If one ever does, their number belongs here as well.
 refer<<<blocks,64>>>(g,nf,nf,uses.get<int2>(nf),refs.get<int>(2*nt),places.get<int>(2*nt),total,2*nt);
 cacheReferences<<<nf,64>>>(g,nf,library.graph,checks);
 buildFailureMap(g,nf,library.graph,checks,nt,library.blocked);
 giveErrors<<<blocks,64>>>(g,library.blocked);
 GPU(cudaDeviceSynchronize());
 for(Buffer*b:{&uses,&refs,&places})GPU(cudaFree(b->data));
 library.items=nf;}
// Marks what the count items of a request use, and writes the program from that. The last `derived` of them were made by derives.
inline ReachList publishUsed(Job g,int count,int tokens,int derived,bool checking=false){
 static Buffer spans,refs,places,ids,seen,used;
 int base=library.items,nf=base+count,words=(nf+31)/32;
 int*zero=used.get<int>(3);unsigned*bits=seen.get<unsigned>(words);
 GPU(cudaMemset(zero,0,3*sizeof(int)));GPU(cudaMemset(bits,0,words*sizeof(unsigned)));
 int2*own=spans.get<int2>(count)-base;int*to=refs.get<int>(2*tokens),*at=places.get<int>(2*tokens);
 ReachChecks checks{own,to,library.errors,at,library.blocked};
 ReachList list{ids.get<int>(nf),zero+1,bits};
 refer<<<(count+63)/64,64>>>(g,base,nf-derived,own,to,at,zero,2*tokens);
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

// Every function of a program is in its image, its derivers too. Only what main reaches can run: a quote in there that
// only a deriver can evaluate is an error. Without main, whatever is no deriver's counts. list.ids holds the frontier.
KERNEL void refuseQuotes(Job g,ReachList list){
 const int lane=threadIdx.x,nf=g.r->nf,entry=g.r->entry;
 __shared__ int end;
 if(g.r->error)return;
 if(entry>=0){if(!lane)list.mark(entry,true);}
 else for(int i=g.base+lane;i<nf;i+=256)if(g.d[i].tag==Fn&&!(g.d[i].flags&DeriveHelper))list.mark(i,true);
 __syncthreads();
 if(!lane)end=*list.count;
 __syncthreads();
 for(int first=0;first<end;){
  const int limit=end;
  __syncthreads();
  for(int j=first+lane;j<limit;j+=256){
   const int id=list.ids[j];const Decl&d=g.d[id];
   if(d.tag==Layer||d.tag==Impl)for(int k=1;k<=d.ops&&id+k<nf;k++)list.mark(id+k,true);
   if(!d.hasBody())continue;
   const Function&h=g.f[id];
   for(int q=0;q<h.no;q++){
    const Op u=h.ir[q];
    if(u.op==Check&&u.a==QuoteCheck)g.r->reduce(5,id>=g.base?int(u.val):entry>=0?g.t[g.d[entry].name].pos:0);
    if(externalRef(u.op)&&unsigned(u.a)<unsigned(nf))list.mark(u.a,true);}}
  __syncthreads();
  if(!lane)end=*list.count;
  __syncthreads();
  first=limit;}}
// Called only after the report download says that the image has such a quote.
inline void checkQuotes(Job g,Report&r){
 static Buffer ids,seen,count;
 const int words=(r.nf+31)/32;
 ReachList list{ids.get<int>(r.nf),count.get<int>(1),seen.get<unsigned>(words)};
 GPU(cudaMemset(list.count,0,sizeof(int)));GPU(cudaMemset(list.seen,0,words*sizeof(unsigned)));
 refuseQuotes<<<1,256>>>(g,list);
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}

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
