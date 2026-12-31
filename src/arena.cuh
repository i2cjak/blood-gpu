#pragma once
#include <algorithm>
#include <cub/device/device_scan.cuh>
// Every function owns one slice of a shared arena, sized from its token span.
// Interpolated names live inside Text tokens, so operation counts also follow text bytes:
// text[j] is the length of all text before token j. Without it, all source bytes count as text.
struct Shape{
 int nodes,ops,names;
 D U bytes()const{
 return (U(nodes)*sizeof(Node)+U(ops)*sizeof(Op)+U(names)*sizeof(Local)+U(ops+1)*sizeof(int)+U(names)*sizeof(int)+15)&~15ull;}
};
D Shape shape(const Job&g,const Decl&d,const int*text){
 // An item of the library that failed may lack its end.
 if(g.keeps()&&d.failure)return {0,0,0};
 int tokens=d.end-d.begin;
 // Without a body there can still be defaults, of parameters or of an enum's payload, whose nodes checkDefaults keeps.
 if(!d.code()&&d.tag!=Test)return {d.tag==Enum||((d.tag==Fn||d.tag==Sig)&&(d.owner<0||g.d[d.owner].tag==Trait))?2*tokens+4:0,0,0};
 int bytes=text?text[d.end]-text[d.begin]:g.t[d.end-1].pos-g.t[d.begin].pos;
 // A call of C copies its arguments there and back, which its short declaration does not show.
 if(d.tag==Sig&&d.intrinsic)return {4,16*tokens+3*bytes+64,2*tokens+16};
 return {2*tokens+4,4*tokens+3*bytes+8,tokens/2+4};}
KERNEL void weigh(Job g,int*text,int n){
 INDEX;if(i<n)text[i]=g.k(g.from+i)==Text?g.t[g.from+i].len:0;}
KERNEL void intern(Job g){
 INDEX+g.base;if(g.r->error||i>=g.r->nf)return;
 if(g.d[i].owner>=0||g.d[i].tag==Impl)return; // found through their owner, or see traits.cuh
 int name=g.d[i].name,member=g.d[i].member;U space=g.d[i].space;
 for(unsigned p=Names::hash(g,name,member,space);;p++){
 int*slot=g.names.slot+(p&g.names.mask),old=atomicCAS(slot,-1,i);
 if(old<0)return;
 if(g.named(old,name,member,space)){atomicMin(slot,i);return;}}}
// One scan gives every item its arena offset and the last namespace declared before it.
struct Slice{U bytes;int space;};
struct Append{__host__ D Slice operator()(Slice a,Slice b)const{return {a.bytes+b.bytes,a.space>b.space?a.space:b.space};}};
KERNEL void measure(Job g,const int*text,Slice*size){
 INDEX;if(i>g.cap)return; // the final zero makes the last offset the total
 int j=g.base+i;
 if(g.r->error||j>=g.r->nf)size[i]={0,0};
 else size[i]={shape(g,g.d[j],text).bytes(),g.d[j].spaces};}
// offset counts from item g.base.
KERNEL void assign(Job g,const int*text,Slice*offset,char*base){
 INDEX+g.base;if(g.r->error||i>=g.r->nf)return;
 // A namespace runs to the next one or to the end of its file.
 Decl&d=g.d[i];d.file=g.fileOf(g.t[d.begin].pos);
 int x=max(offset[(d.owner<0?i:d.owner)-g.base].space,g.r->lead);
 if(x&&g.t[x].pos>=g.files[d.file]){
 d.space=Names::extend(g,0,x);
 while(g.k(x+1)=='.'&&g.k(x+2)=='a')d.space=Names::extend(g,d.space,x+=2);}
 d.where=d.space?x:0;d.inside=d.space;
 // A path that starts with a namespace is absolute. One that starts with a type is relative.
 if(d.owner<0&&d.tag!=Impl&&d.tag!=Test){
 int q=d.name;while(g.k(q-1)=='.'&&g.k(q-2)=='a')q-=2;
 if(q<d.name){if(!g.upper(q))d.space=d.where=0;for(;q<d.name;q+=2)d.space=Names::extend(g,d.space,q);}}
 Shape z=shape(g,d,text);Function&f=g.f[i];char*p=base+offset[i-g.base].bytes;
 f.nn=f.root=f.no=f.nl=f.len=f.start=0;f.nodes=z.nodes;f.ops=z.ops;f.names=z.names;
 f.ir=(Op*)p;p+=U(z.ops)*sizeof(Op);
 f.tree=(Node*)p;p+=U(z.nodes)*sizeof(Node);
 f.locals=(Local*)p;p+=U(z.names)*sizeof(Local);
 f.pc=(int*)p;p+=U(z.ops+1)*sizeof(int);
 f.scope=(int*)p;}
// Reads the report and returns the item count of the request, which sizes every later launch. The token count is known only for large
// sources, where exact text lengths save more memory than they cost time. Function bodies go to `bodies`.
inline int allot(Job g,int tokens,Report&r,Buffer&bodies=scratch){
 static Buffer sizes,temp,texts;
 int blocks=(g.cap+63)/64,n=g.cap+1;
 GPU(cudaMemset(g.names.slot,255,(g.names.mask+1)*sizeof(int)));
 Slice*size=sizes.get<Slice>(2*n),*offset=size+n,total;size_t need=0,more=0;
 GPU(cub::DeviceScan::ExclusiveScan(nullptr,need,size,offset,Append{},Slice{0,0},n));
 int*text=nullptr;
 if(tokens>=0){
 int words=tokens-g.from+1;text=texts.get<int>(words);
 weigh<<<(words+255)/256,256>>>(g,text,words);
 GPU(cub::DeviceScan::ExclusiveSum(nullptr,more,text,text,words));
 GPU(cub::DeviceScan::ExclusiveSum(temp.get<char>(more),more,text,text,words));
 text-=g.from;}
 measure<<<(n+63)/64,64>>>(g,text,size);
 GPU(cub::DeviceScan::ExclusiveScan(temp.get<char>(need),need,size,offset,Append{},Slice{0,0},n));
 GPU(cudaMemcpy(&total,offset+g.cap,sizeof total,cudaMemcpyDeviceToHost));
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));
 int items=r.error?1:std::max(1,std::min(r.nf-g.base,g.cap));
 assign<<<(items+63)/64,64>>>(g,text,offset,bodies.get<char>(total.bytes+16));
 intern<<<(items+63)/64,64>>>(g);
 return items;}
