#pragma once
#include "tree.cuh"
// Memory a call allocated is released when it returns, unless something could still point to it.
// The caller can only be reached through the result, an error record, a mut parameter, a function
// it passed in, or a service. So those must be unable to carry a pointer out:
//  RegionFlat   the result is a number, a bool, unit or an enum without payloads
//  RegionWords  it is one record of such values, which moves down to where the call began
//  RegionBytes  it is a string, likewise
// Three kinds of memory outlive any call: rt_alloc returns addresses as plain u64, a const is built
// on first use, and a Cell can be written through a plain parameter. All raise the floor word, which
// no release goes below.
// RegionClean is added when a call can hand memory it made to its caller only through its result.
//
// A loop pass releases what it allocated in the same way, when it stored none of it in a local or
// a record that is older than the pass. HeapMark and HeapReset stand around each loop, and enclose
// turns them into HeapNop where that is not certain.
enum {RegionNone,RegionFlat,RegionWords,RegionBytes,RegionClean,RegionConst=-1};
enum {
 HeapMark=796,  // a = frame slot that keeps where the heap stands, val = first local made inside the loop
 HeapReset,     // a = the same slot. Ends a pass
 HeapNop};
D bool flat(Job&g,int ty){
 for(int n=0;n<8&&ty>=Named&&ty<Named+g.r->nf&&g.d[ty-Named].tag==Refined;n++)ty=g.d[ty-Named].types[0];
 if(integer(ty)||floating(ty)||ty==Bool||ty==Unit)return true;
 if(g.types.kind(ty)==SimdOf&&g.types.a(ty)==Bool)return true;
 if(ty<Named||ty>=Named+g.r->nf)return false;
 Decl&d=g.d[ty-Named];return d.tag==Enum&&!d.arity&&!d.generics;}
D __noinline__ int regionResult(Job&g,int ty){
 if(flat(g,ty))return RegionFlat;
 if(ty==Str)return RegionBytes;
 int k=g.types.kind(ty),a=g.types.a(ty),b=g.types.b(ty);
 if(k==OptionOf||k==ArrayOf)return flat(g,a)?RegionWords:RegionNone;
 if(k==ResultOf)return flat(g,a)&&flat(g,b)?RegionWords:RegionNone;
 if(k==TupleOf){
 for(int q=a;q;q=g.types.b(q))if(!flat(g,g.types.a(q)))return RegionNone;
 return RegionWords;}
 if(ty<Named||ty>=Named+g.r->nf)return RegionNone;
 Decl&d=g.d[ty-Named];if(d.generics||(d.tag!=Struct&&d.tag!=Enum))return RegionNone;
 int n=d.tag==Struct?d.count:d.arity;Members&part=d.tag==Struct?d.types:d.params;
 for(int j=0;j<n;j++)if(!flat(g,part[j]))return RegionNone;
 return RegionWords;}
// Whether a value of this type can hold a function, whose closure may write to its parent's
// locals, or with views, a view or slice. Of a type too large to look through, this assumes a function
// but no view; with known, neither.
D __noinline__ bool holds(Job&g,int ty,bool views,bool known=false){
 int seen[24],n=0;bool full=false;
 // Each type is looked through once, so a type may contain itself.
 auto add=[&](int q){
 if(q<Named)return;
 for(int j=0;j<n;j++)if(seen[j]==q)return;
 if(n<24)seen[n++]=q;else full=true;};
 add(ty);
 for(int i=0;i<n;i++){
 int q=seen[i],k=g.types.kind(q);
 if(views?k==SliceOf:k==FnOf||k==BareFnOf||k==Failing)return true;
 if(k==FnOf||k==BareFnOf||k==Failing)continue;
 if(k){
 add(g.types.a(q));
 if(k!=ArrayOf&&k!=SimdOf)add(g.types.b(q));
 }else if(q<Named+g.r->nf){
 Decl&d=g.d[q-Named];
 if(views&&(d.tag==Struct||d.tag==Enum)&&d.views)return true;
 int parts=d.tag==Struct?d.count:d.tag==Enum?d.arity:d.tag==Refined?1:0;
 for(int j=0;j<parts;j++)add(d.tag==Enum?d.params[j]:d.types[j]);}}
 return full&&!views&&!known;}
D bool callable(Job&g,int ty){return holds(g,ty,false);}
// What the signature of d allows. Runs once all signatures are known.
D __noinline__ int regionOf(Job&g,Decl&d){
 if(d.tag!=Fn||d.needs||d.intrinsic||(d.owner>=0&&g.d[d.owner].tag!=Impl))return RegionNone;
 for(int j=0;j<d.count;j++)
 if(!flat(g,d.types[j])&&((d.muts>>j&1)||callable(g,d.types[j])))return RegionNone;
 int kept=regionResult(g,d.ret);
 // The address of a C path of std points to a copy, see expandIntrinsic.
 if(kept==RegionWords&&g.keeps()&&d.ret>=Named&&d.ret<Named+g.r->nf&&g.eq(g.d[d.ret-Named].name,"RawCPath"))return RegionNone;
 return RegionClean|kept;}
