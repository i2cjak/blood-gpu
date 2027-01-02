#pragma once
#include <cub/block/block_scan.cuh>
#include <cub/device/device_radix_sort.cuh>

// Stable declaration IDs: cached items [0,base), program items [base,nf).
// The cache is built once from final IR, after speculative lowering has ended.
// Allocate spans[base] and edges[capacity], zero *used before building.
// One edge per reference instruction, so the sum of the IR lengths suffices.
struct ReachGraph {int2*spans;int*edges;int*used;int capacity;};
// Optional dependencies with no code edge (e.g. a type or folded constant).
// spans[id]={offset,count} in refs. errors[id] = byte<<32|code, zero on success.
struct ReachChecks {
 const int2*spans=nullptr;const int*refs=nullptr;const U*errors=nullptr;
 const int*positions=nullptr; // program byte parallel to refs
 const U*blocked=nullptr;   // optional transitive failure map computed below
 D bool failed(Job&g,int i,int pos=-1)const{
   U e=blocked?blocked[i]:errors?errors[i]:0;
   if(e)g.r->reduce(int(e),pos>=0?pos:int(e>>32));
   return e!=0;
 }
 D bool check(Job&g,int base,int i,int lane,int step)const{
   if(!spans||(blocked&&i<base))return false;
   bool bad=false;
   int2 s=spans[i];
   for(int j=lane;j<s.y;j+=step){
     int target=refs[s.x+j];
     if(unsigned(target)>=unsigned(base))g.r->reduce(8,0);
     else bad|=failed(g,target,positions&&i>=base?positions[s.x+j]:-1);
   }
   return bad;
 }
};

// ImplTable stores the owner. Its method declarations are contiguous, even
// when their slot order differs. Other indirect calls originate from Address.
// CodeAddr and CallLocal point inside the current function, not at a declaration.
D bool externalRef(int op){return op==Invoke||op==Address||op==ImplTable;}
KERNEL void cacheReferences(Job g,int base,ReachGraph graph,ReachChecks checks={}){
 int i=blockIdx.x,lane=threadIdx.x;if(i>=base)return;
 if(!g.d[i].hasBody()||(checks.errors&&checks.errors[i])){
   if(!lane)graph.spans[i]={0,0};
   return;
 }
 Function&f=g.f[i];int count=0,offset,total;
 for(int j=lane;j<f.no;j+=64)count+=externalRef(f.ir[j].op);
 using Scan=cub::BlockScan<int,64>;
 __shared__ Scan::TempStorage scan;
 __shared__ int first;
 Scan(scan).ExclusiveSum(count,offset,total);
 if(!lane){
   first=total?atomicAdd(graph.used,total):0;
   if(first<0||first>graph.capacity-total){g.r->reduce(8,0);first=-1;}
   graph.spans[i]=first<0?make_int2(0,0):make_int2(first,total);
 }
 __syncthreads();
 if(first<0||!count)return;
 int at=first+offset;
 for(int j=lane;j<f.no;j+=64){
   Op u=f.ir[j];if(!externalRef(u.op))continue;
   if(unsigned(u.a)>=unsigned(base)){g.r->reduce(8,0);return;}
   graph.edges[at++]=u.op==ImplTable?~u.a:u.a;
 }
}

// Optional load-time pass. Reverse every dependency, including type-only
// edges. Each failed item propagates to all its dependents once, even in a
// cycle. Only blocked[base] must survive after propagateFailures returns.
// Zero used, count and blocked; initialize heads[base] to -1. Allocate
// queue[base] and links[capacity]. Capacity sufficient for all valid input:
// graph.capacity + number of std refs + base (owned methods).
struct ReachReverse {
 int*heads;int2*links;int*used;int capacity;
 U*blocked;int*queue,*count;
 D void append(Job&g,int base,int from,int to)const{
   if(unsigned(to)>=unsigned(base)){g.r->reduce(8,0);return;}
   int k=atomicAdd(used,1);
   if(unsigned(k)>=unsigned(capacity)){g.r->reduce(8,0);return;}
   links[k]={from,atomicExch(heads+to,k)};
 }
 D void block(int id,U key)const{
   if(!atomicCAS(blocked+id,0ull,key))queue[atomicAdd(count,1)]=id;
 }
};
KERNEL void reverseReferences(Job g,int base,ReachGraph graph,ReachChecks checks,ReachReverse rev,int*order){
 INDEX;if(i>=base)return;
 order[i]=i;
 int2 s=graph.spans[i];
 for(int j=0;j<s.y;j++){
   int edge=graph.edges[s.x+j];
   rev.append(g,base,i,edge<0?~edge:edge);
 }
 if(checks.spans){
   s=checks.spans[i];
   for(int j=0;j<s.y;j++)rev.append(g,base,i,checks.refs[s.x+j]);
 }
 if(g.d[i].tag==Layer||g.d[i].tag==Impl){
   int n=g.d[i].ops;
   if(unsigned(n)>unsigned(base-i-1)){g.r->reduce(8,0);return;}
   for(int j=1;j<=n;j++)rev.append(g,base,i,i+j);
 }
}
// Visit failures in ascending (position,code) order. Exhaust each reverse
// frontier before starting the next one. First discovery therefore gives the
// minimum diagnostic even on cyclic graphs. No item is ever enqueued twice.
KERNEL void propagateFailures(ReachReverse rev,int base,const U*keys,const int*ids){
 __shared__ int first,end,next;
 __shared__ U key;
 if(!threadIdx.x){
   first=end=next=0;
   int hi=base;
   while(next<hi){int mid=(next+hi)/2;if(keys[mid])hi=mid;else next=mid+1;}
 }
 __syncthreads();
 for(;;){
   if(!threadIdx.x){
     first=end;end=*rev.count;
     while(first==end&&next<base){
       key=keys[next];rev.block(ids[next++],key);end=*rev.count;
     }
   }
   __syncthreads();
   if(first==end)return;
   for(int j=first+threadIdx.x;j<end;j+=blockDim.x){
     int id=rev.queue[j];
     for(int k=rev.heads[id];k>=0;k=rev.links[k].y)rev.block(rev.links[k].x,key);
   }
   __syncthreads();
 }
}

#ifndef KERNELS_ELSEWHERE
// Called once per cache build. refs is the number of std reference slots,
// excluding program spans. Caller supplies errors[base] and blocked[base].
inline void buildFailureMap(Job g,int base,ReachGraph graph,ReachChecks checks,int refs,U*blocked){
 if(!base)return;
 static Buffer links,indices,keys,temp;
 int capacity=graph.capacity+refs+base;
 int*aux=indices.get<int>(4ull*base+2);
 U*sorted=keys.get<U>(base);
 ReachReverse rev{aux,links.get<int2>(capacity),aux+4*base,capacity,blocked,aux+base,aux+4*base+1};
 int*order=aux+2*base,*ids=aux+3*base;
 GPU(cudaMemset(aux,255,sizeof(int)*base));
 GPU(cudaMemset(rev.used,0,2*sizeof(int)));
 GPU(cudaMemset(blocked,0,sizeof(U)*base));
 reverseReferences<<<(base+127)/128,128>>>(g,base,graph,checks,rev,order);
 size_t need=0;
 GPU(cub::DeviceRadixSort::SortPairs(nullptr,need,checks.errors,sorted,order,ids,base));
 GPU(cub::DeviceRadixSort::SortPairs(temp.get<char>(need),need,checks.errors,sorted,order,ids,base));
 propagateFailures<<<1,256>>>(rev,base,sorted,ids);
}
#endif

// Request storage: ids[nf], count[1], seen[ceil(nf/32)]. Zero count and seen
// per request. ids is first the frontier queue, then the sorted publication list.
struct ReachList {
 int*ids,*count;unsigned*seen;
 D void mark(int id,bool queue)const{
   unsigned bit=1u<<(id&31);
   unsigned old=atomicOr(seen+(id>>5),bit);
   if(queue&&!(old&bit))ids[atomicAdd(count,1)]=id;
 }
 D void edge(Job&g,int base,int target,ReachChecks checks)const{
   int i=target<0?~target:target;
   if(unsigned(i)>=unsigned(g.r->nf)){g.r->reduce(8,0);return;}
   if(i>=base)return; // program code is already a root
   if(target>=0){mark(i,true);return;}
   if(checks.failed(g,i))return;
   if(g.d[i].tag!=Impl||unsigned(g.d[i].ops)>unsigned(base-i-1)){g.r->reduce(8,0);return;}
   for(int j=1;j<=g.d[i].ops;j++)mark(i+j,true);
 }
};

// One 64-thread block per program declaration. A program item is never queued.
KERNEL void seedReferences(Job g,int base,ReachList list,ReachChecks checks={}){
 int i=base+blockIdx.x,lane=threadIdx.x;
 U phase=cuda::atomic_ref<U,cuda::thread_scope_device>(g.r->grid).load(cuda::memory_order_relaxed);
 if(phase&&phase!=Report::launch())return;
 if(i>=g.r->nf)return;
 // An actual source use has priority over the enclosing declaration's
 // fallback position. All lanes finish their checks before testing the flag.
 if(checks.spans&&__syncthreads_or(checks.check(g,base,i,lane,64)))return;
 if(!g.d[i].hasBody())return;
 if(!lane)list.mark(i,false);
 Function&f=g.f[i];
 for(int j=lane;j<f.no;j+=64){
   Op u=f.ir[j];if(!externalRef(u.op))continue;
   if(u.a<0){g.r->reduce(8,0);return;}
   if(checks.blocked&&u.a<base&&checks.blocked[u.a]){
     // IR has no per-op source position. Use the referring declaration.
     int pos=g.t?g.t[g.d[i].name].pos:0;
     checks.failed(g,u.a,pos);continue;
   }
   list.edge(g,base,u.op==ImplTable?~u.a:u.a,checks);
 }
}

// A single 256-thread CTA drains frontiers without a grid barrier or a
// host round trip per graph level. Each cached node enters the queue once.
KERNEL void followReferences(Job g,int base,ReachGraph graph,ReachList list,ReachChecks checks={}){
 if(g.r->error)return;
 int lane=threadIdx.x;
 __shared__ int end;
 if(!lane)end=*list.count;
 __syncthreads();
 for(int first=0;first<end;){
   int limit=end;
   for(int j=first+lane;j<limit;j+=256){
     int id=list.ids[j];
     if(checks.failed(g,id))continue;
     if(!g.d[id].hasBody()){if(!(g.d[id].flags&NeedClone))g.r->reduce(8,0);continue;}
     if(int asked=g.d[id].flags&(WorkerBinding|ReadsHeap|Wipes))
       atomicOr(&g.r->features,(asked&WorkerBinding?ReachedWorker:0)|(asked&ReadsHeap?ReachedCounter:0)|(asked&Wipes?ReachedWipe:0));
     checks.check(g,base,id,0,1);
     if(g.d[id].tag==Layer){
       int ops=g.d[id].ops;
       if(unsigned(ops)>unsigned(base-id-1)){g.r->reduce(8,0);continue;}
       for(int k=1;k<=ops;k++)list.mark(id+k,true);
     }
     int2 span=graph.spans[id];
     for(int k=0;k<span.y;k++)list.edge(g,base,graph.edges[span.x+k],checks);
   }
   __syncthreads();
   if(!lane)end=*list.count;
   __syncthreads();
   first=limit;
 }
 // Ascending IDs make the ELF independent of the order of racing discoveries.
 using Scan=cub::BlockScan<int,256>;
 __shared__ Scan::TempStorage scan;
 int words=(g.r->nf+31)/32,total=0;
 for(int start=0;start<words;start+=256){
   int j=start+lane,offset,sum;
   unsigned bits=j<words?list.seen[j]:0;
   Scan(scan).ExclusiveSum(__popc(bits),offset,sum);
   while(bits){list.ids[total+offset++]=32*j+__ffs(bits)-1;bits&=bits-1;}
   total+=sum;
   __syncthreads();
 }
 if(!lane)*list.count=total;
}
