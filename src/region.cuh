#pragma once
#include "tree.cuh"
// Memory a call allocated is released when it returns, unless something could still point to it.
// The caller can only be reached through the result, an error record, a mut parameter, a function
// it passed in, or a service. So those must be unable to carry a pointer out:
//  RegionFlat   the result is a number, a bool, unit or an enum without payloads
//  RegionWords  it is one record of such values, which moves down to where the call began
//  RegionBytes  it is a string, likewise
// Two kinds of memory outlive any call: rt_alloc returns addresses as plain u64, and a const is
// built on first use. Both raise the floor word, which no release goes below.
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
 int n=d.tag==Struct?d.count:d.arity;const int*part=d.tag==Struct?d.types:d.params;
 for(int j=0;j<n;j++)if(!flat(g,part[j]))return RegionNone;
 return RegionWords;}
// Whether a value of this type can hold a function, whose closure may write to its parent's
// locals. Gives up, with true, on types too large to look through.
D __noinline__ bool callable(Job&g,int ty){
 int todo[24],n=0;todo[n++]=ty;
 for(int budget=48;n;budget--){
 if(!budget)return true;
 int q=todo[--n],k=g.types.kind(q);
 if(k==FnOf||k==Failing)return true;
 if(k){
 int x=g.types.a(q),y=(k==ArrayOf||k==SimdOf)?0:g.types.b(q);
 if(n+2>24)return true;
 if(x)todo[n++]=x;
 if(y)todo[n++]=y;
 }else if(q>=Named&&q<Named+g.r->nf){
 Decl&d=g.d[q-Named];
 int parts=d.tag==Struct?d.count:d.tag==Enum?d.arity:d.tag==Refined?1:0;
 if(n+parts>24)return true;
 for(int j=0;j<parts;j++)todo[n++]=d.tag==Enum?d.params[j]:d.types[j];}}
 return false;}
// What the signature of d allows. Runs once all signatures are known.
D __noinline__ int regionOf(Job&g,Decl&d){
 if(d.tag!=Fn||d.needs||d.intrinsic||(d.owner>=0&&g.d[d.owner].tag!=Impl))return RegionNone;
 for(int j=0;j<d.count;j++)
 if(!flat(g,d.types[j])&&((d.muts>>j&1)||callable(g,d.types[j])))return RegionNone;
 return RegionClean|regionResult(g,d.ret);}
