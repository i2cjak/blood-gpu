#pragma once
#include <climits>
// Same weights and tie break as allocate. One warp owns the function and
// combines repeated references to the same local before updating its weight.
D void weighLocal(Local*locals,Op u,int scale){
 unsigned used=__ballot_sync(0xffffffff,u.op==Load||u.op==Store);
 if(u.op==Load||u.op==Store){
 unsigned group=__match_any_sync(used,u.a);
 if(threadIdx.x==__ffs(group)-1)locals[u.a].weight+=scale*__popc(group);}
 // The next batch can have a different leader for this local.
 __syncwarp();}

// Each lane tracks one open loop. Split batches at loop boundaries and
// accumulate every span into all enclosing loops, including nested stores.
// The ballot masks describe the same 32 IR operations used for weighting.
struct WarpRegions{
 int depth=0,start=0,firstLocal=0;
 bool any=false,inside=false,escape=false;
 D __forceinline__ void scan(Job&g,Function&h,int base,Op u,bool constant){
   constexpr unsigned all=0xffffffff;
   unsigned made=__ballot_sync(all,allocates(g,u));
   any|=made!=0;
   if(!h.mark)return;
   unsigned opens=__ballot_sync(all,u.op==HeapMark);
   unsigned edges=opens|__ballot_sync(all,u.op==HeapReset);
   if(!depth&&!edges)return;
   unsigned lost=__ballot_sync(all,leaks(g,u));
   int local=u.op==Store&&!flat(g,h.locals[u.a].ty)?u.a:INT_MAX;
   int lane=threadIdx.x;
   unsigned rest=all;
   for(;;){
     unsigned edge=edges&-edges,span=rest&(edge-1);
     if(depth){
       int low=__reduce_min_sync(all,span&(1u<<lane)?local:INT_MAX);
       if(lane<depth){
         inside|=(made&span)!=0;
         escape|=(lost&span)!=0||low<firstLocal;
       }
     }
     if(!edges)break;
     int src=__ffs(edge)-1,index=base+src;
     if(opens&edge){
       int first=__shfl_sync(all,int(u.val),src);
       if(depth<RegionDepth){
         if(lane==depth){start=index;firstLocal=first;inside=false;escape=constant;}
       }else{
         // The scalar stack propagates an untracked loop's escape
         // through every parent as it unwinds.
         escape=true;
         if(!lane)h.ir[index].op=HeapNop;
       }
       ++depth;
     }else{
       --depth;
       if(depth>=RegionDepth){if(!lane)h.ir[index].op=HeapNop;}
       else if(lane==depth&&(!inside||escape))h.ir[start].op=h.ir[index].op=HeapNop;
     }
     edges^=edge;rest&=~(edge|(edge-1));
   }
 }
};

// One warp for function i.
D __noinline__ void allocateFor(Job&g,int i){
 int lane=threadIdx.x;
 if(!g.d[i].hasBody()||(g.keeps()&&g.d[i].failure))return;
 Function&h=g.f[i];
 WarpRegions regions;
 for(int base=0;base<h.no;base+=32){
 int j=base+lane;
 Op u=j<h.no?h.ir[j]:Op{};
 weighLocal(h.locals,u,1);
 regions.scan(g,h,base,u,g.d[i].tag==Const);
 __syncwarp(); // marker rewrites must be visible to back-edge reads
 // Each back edge contributes an extra pass over its half-open interval.
 unsigned edges=__ballot_sync(0xffffffff,u.op==Jump&&u.a<j);
 for(;edges;edges&=edges-1){
 int src=__ffs(edges)-1,end=base+src;
 int begin=__shfl_sync(0xffffffff,u.a,src);
 for(int p=begin;p<end;p+=32)
 weighLocal(h.locals,p+lane<end?h.ir[p+lane]:Op{},8);}}
 for(int reg=0;reg<4;reg++){
 int weight=INT_MIN,index=INT_MAX;
 for(int j=lane;j<h.nl;j+=32){
 Local v=h.locals[j];
 if(!v.reg&&v.weight>=0&&(index==INT_MAX||v.weight>weight)){weight=v.weight;index=j;}}
 int best=__reduce_max_sync(0xffffffff,weight);
 int winner=__reduce_min_sync(0xffffffff,best==weight?index:INT_MAX);
 if(winner==INT_MAX)break;
 if(!lane)h.locals[winner].reg=reg?11+reg:3;
 __syncwarp();}
 __syncwarp(); // finishRegion adds a local, and the lanes above still read the count
 if(!lane)finishRegion(g.d[i],h,regions.any);}
KERNEL void __maxnreg__(38) allocateWarp(Job g,int part){
 int i=g.base+blockIdx.x;if(!g.r->error&&g.mine(i,part))allocateFor(g,i);}
