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
// A library shortage replays the whole library. A leading record literal can
// expand defaults from other declarations, and unpacking a moved record can
// emit a deep copy. Neither cost is visible in the length of the function.
D void recordRoom(Job&g,const Decl&d,Shape&z){
 int j=d.body+1;
 if(j>=d.end)return;
 bool binding=g.eq(j,W("let"));
 if(binding)j++;
 if(j>=d.end||g.k(j)!='a')return;
 while(j+2<d.end&&g.k(j+1)=='.'&&g.k(j+2)=='a')j+=2;
 if(j+1>=d.end||g.k(j+1)!='{'||!g.upper(j))return;
 if(!binding){
 constexpr int defaults=64;
 z.nodes+=defaults;
 // An empty literal can expand entirely from defaults (including nested
 // records). ownBody needs two pc words per added node for ctx and role.
 if(j+2<d.end&&g.k(j+2)=='}')z.ops+=2*defaults;
 return;}
 int end=g.t[j+1].mate;
 if(end>j+1&&end+2<d.end&&g.k(end+1)=='='&&g.eq(end+2,W("move")))z.ops+=192;}
D Shape shape(Job&g,const Decl&d,const int*text){
 // An item of the library that failed may lack its end.
 if(g.keeps()&&d.failure)return {0,0,0};
 int tokens=d.end-d.begin;
 if(d.tag==Impl)return {0,int(sizeof(Room)/sizeof(Op)),0}; // for repeated()
 // Without a body there can still be defaults, of parameters, fields or an enum's payload, whose nodes
 // checkDefaults and fieldNodes keep.
 if(!d.code()&&d.tag!=Test)return {d.tag==Enum||d.tag==Struct||((d.tag==Fn||d.tag==Sig)&&(d.owner<0||g.d[d.owner].tag==Trait))?2*tokens+4:0,0,0};
 int bytes=text?text[d.end]-text[d.begin]:g.t[d.end-1].pos-g.t[d.begin].pos;
 // A call of C copies its arguments there and back, which its short declaration does not show.
 if(d.tag==Sig&&d.intrinsic)return {4,16*tokens+3*bytes+64,2*tokens+16};
 // A short body can write out more than its text shows: every field for `a < b` of a derived struct. So each gets
 // operations and names on top: all of it up to 10,900 items, less above, none from 32,768 items on (at most 45 MB).
 int more=max(0,min(64,(1<<20)/max(g.cap,1)-32));
 Shape z{2*tokens+4,4*tokens+3*bytes+8+3*more,tokens/2+4+more};
 if(g.keeps()&&d.tag==Fn&&d.body)recordRoom(g,d,z);
 return z;}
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
D Shape scaledShape(Job&g,const Decl&d,const int*text,int shift){
 Shape z=shape(g,d,text);
 z.nodes<<=shift;z.ops<<=shift;z.names<<=shift;
 return z;}
// Append produces offsets, never new requests. The input and output
// arrays are disjoint, and only size[i].shift survives a retry.
struct Append{__host__ D Slice operator()(Slice a,Slice b)const{return {a.bytes+b.bytes,a.space>b.space?a.space:b.space,0};}};
// It also counts the warps in which the longest item is more than twice the average. Where most are like that, functions
// that share a warp wait for each other, see analyse().
KERNEL void measure(Job g,const int*text,Slice*size,bool replay){
 INDEX;U own=0;
 if(i<=g.cap){ // the final zero makes the last offset the total
 int j=g.base+i;
 if(g.r->error||j>=g.r->nf)size[i]={0,0};
 else{
 int shift=replay?size[i].shift:0;
 own=scaledShape(g,g.d[j],text,shift).bytes();size[i]={own,g.d[j].spaces,shift};}}
 U most=own,all=own;
 for(int k=16;k;k>>=1){U o=__shfl_xor_sync(~0u,most,k);most=max(most,o);all+=__shfl_xor_sync(~0u,all,k);}
 if(!(threadIdx.x&31)&&most*16>all)atomicAdd(&static_cast<RequestReport*>(g.r)->uneven,1);}
// offset counts from item g.base.
KERNEL void assign(Job g,const int*text,Slice*offset,char*base,Slice*size,bool replay){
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
 Shape z=scaledShape(g,d,text,replay?size[i-g.base].shift:0);Function&f=g.f[i];char*p=base+offset[i-g.base].bytes;
 f.nn=f.root=f.no=f.nl=f.len=f.start=0;f.nodes=z.nodes;f.ops=z.ops;f.names=z.names;
 f.ir=(Op*)p;p+=U(z.ops)*sizeof(Op);
 f.tree=(Node*)p;p+=U(z.nodes)*sizeof(Node);
 f.locals=(Local*)p;p+=U(z.names)*sizeof(Local);
 f.pc=(int*)p;p+=U(z.ops+1)*sizeof(int);
 f.scope=(int*)p;
 if(i==g.base){
 auto*rep=static_cast<RequestReport*>(g.r);
 rep->sizes=size;rep->growth=0;rep->firstShort=0x7fffffff;}}
// Reads the report and returns the item count of the request, which sizes every later launch. The token count is known only for large
// sources, where exact text lengths save more memory than they cost time. Function bodies go to `bodies`.
// The sizes of the items lie behind their offsets, and behind them those of the items that derives add.
inline Buffer itemSizes;
inline int unevenWarps; // of the last request, see measure()
inline int allot(Job g,int tokens,Report&r,Buffer&bodies=scratch,bool replay=false){
 static Buffer temp,texts;
 int n=g.cap+1;
 GPU(cudaMemset(g.names.slot,255,(g.names.mask+1)*sizeof(int)));
 Slice*offset=itemSizes.get<Slice>(2*n),*size=offset+n,total;size_t need=0,more=0;
 GPU(cub::DeviceScan::ExclusiveScan(nullptr,need,size,offset,Append{},Slice{0,0},n));
 int*text=nullptr;
 if(tokens>=0){
 int words=tokens-g.from+1;text=texts.get<int>(words);
 weigh<<<(words+255)/256,256>>>(g,text,words);
 GPU(cub::DeviceScan::ExclusiveSum(nullptr,more,text,text,words));
 GPU(cub::DeviceScan::ExclusiveSum(temp.get<char>(more),more,text,text,words));
 text-=g.from;}
 measure<<<(n+63)/64,64>>>(g,text,size,replay);
 GPU(cub::DeviceScan::ExclusiveScan(temp.get<char>(need),need,size,offset,Append{},Slice{0,0},n));
 // One wait for both, which saves 4 to 9 us a compile. To ask for the report first, so that the scan could leave
 // out the unused tail, took longer than the tail does.
 struct Back{Slice total;RequestReport r;};
 static Back*back=nullptr;if(!back)GPU(cudaMallocHost(&back,sizeof*back));
 GPU(cudaMemcpyAsync(&back->total,offset+g.cap,sizeof total,cudaMemcpyDeviceToHost));
 GPU(cudaMemcpyAsync(&back->r,g.r,sizeof back->r,cudaMemcpyDeviceToHost));
 GPU(cudaStreamSynchronize(nullptr));
 total=back->total;r=back->r;unevenWarps=back->r.uneven;
 int items=r.error?1:std::max(1,std::min(r.nf-g.base,g.cap));
 assign<<<(items+63)/64,64>>>(g,text,offset,bodies.get<char>(total.bytes+16),size,replay);
 intern<<<(items+63)/64,64>>>(g);
 return items;}
