#pragma once
#include <cstdio>
#include <cstdlib>
#include <chrono>
#include <new>
#include <vector>
#include <cuda_runtime.h>
#include <cuda/atomic>
#define GPU(call) do{cudaError_t e_=(call);if(e_!=cudaSuccess){fprintf(stderr,"%d: %s\n",__LINE__,cudaGetErrorString(e_));exit(2);}}while(0)
#define D __device__
#define KERNEL __global__
#define INDEX int i=blockIdx.x*blockDim.x+threadIdx.x
using U=unsigned long long;
#include "keywords.cuh"
enum {Eq=256,Ne,Le,Ge,And,Or,Arrow,Range,PlusEq,MinusEq,Text,Hole,Dots};
struct Token{int pos,len,k,mate;};
// The functions a deriver writes are tokens too, see plan_text.cuh. There an identifier can stand for one
// declaration or type, whatever its text finds: its mate is DeclToken or TypeToken less the number.
constexpr int DeclToken=-1000,TypeToken=-(1<<29);
// Empty tokens around the stream, so that looking around needs no bounds check. The names of
// hidden locals are below 0 and are looked up there too.
constexpr int Before=4,After=16;
// Nesting is limited by the stack it really uses, since frames differ by construct and build.
// Past the end of the stack the GPU faults and takes the server with it. The reserve is for the
// calls below the last check.
constexpr int StackBytes=20480,StackReserve=5120;
D inline U stackAt(){U a;asm volatile("stacksave.u64 %0;":"=l"(a));return a;} // it grows down
D inline bool stackLow(U top){return top-stackAt()>StackBytes-StackReserve;}
// Which functions a launch handles. In large programs main is by far the
// longest and one lane reads it, so it runs beside the others, in a stream of its own.
enum Part{Everyone,Others,Main,DeriveOnly};
// Stages that may overlap order their errors: an error of parse comes before one of resolve, and
// that before one of own, whichever is found first. The number lies above the byte in Report.pos.
enum Stage{Alone,Parsing,Resolving,Owning};
constexpr int StageShift=29; // a library and a request have up to 128 MiB each
// What a request contains, as bits of Report.features. Every bit is named here, so that two never share one.
enum ReportFeature:int{
 FeatureLaws=1, // a rule with a call or an equality: helper certificates are needed
 FeatureLayouts=4, // a generic function: finishLayouts settles which layout words it needs
 LocalCloneTarget=8, // a type of the request can need a generated clone
 ReachedWorker=32, // worker binding reached by this request
 ReachedCounter=64, // std.perf.heap_allocs, heap_bytes or buffer_copies is reached: see counter.cuh
 ReachedWipe=128, // an operation that wipes memory is reached: see wipe.cuh
 HoldsQuote=256, // a function in the image has a quote that only a deriver can evaluate: see refuseQuotes()
 HasPayloadTypes=1024, // the request declares a type that may contain another one
 HasLinearType=2048, // the request declares a linear type
 StartsThreads=16384, // the request calls pthread_create, see Writer::fixed
 FeatureDeriveSlots=4096, // a type lists derives that run a @deriver
 Doubtful=8192}; // main was refused before it was known what its callees write, see ownBody()
// CUDA is little-endian. Reduce (stage,byte,code) as one aligned unsigned key.
// grid identifies the first failed kernel launch. Only its workers may continue.
struct alignas(8) Report{
 int error,pos=0x7fffffff,bytes,nt,nf,entry;
 // Namespace placement consumes lead during allot. Only layout and publish use ltStart.
 union {int lead=0;int ltStart;};
 int features=0;
 U grid=0;
 Report*shared=nullptr;
 union{
 U*own=nullptr; // of a worker: keeps the error of its item, while the kept part is compiled
 U writers;};   // of the shared one: Source::mark of each method that takes a number as mut
 // Request a full pass for special strings or delimiter nesting beyond 127 levels.
 int special=0;
 bool started=false,quiet=false; // started: main has a core, see headStart; quiet: test body
 unsigned short typesFull=0; // only a complete unsuccessful request-table probe sets this
 int main=0; // the tokens of main
 int needClone=0; // generated recursive/shared clone functions requested and not built yet, see buildClones
 // Code for this program would be thrown away: it has an error, or calls clone functions that are still to be built.
 D bool idle()const{return (error|needClone)!=0;} // both reads at once
 // The byte an error is at.
 int where()const{return pos&((1<<StageShift)-1);}
 D static U launch(){U id;asm("mov.u64 %0, %%gridid;":"=l"(id));return id+1;}
 D __noinline__ void reduce(int code,int byte){
 Report*dst=shared?shared:this;
 if(shared){
 if(error)return; // suppress cascading errors from this worker
 error=code;if(quiet&&code!=10&&code!=8)return;
 if(own){U e=(U(byte)<<32)|unsigned(code);if(!*own||e<*own)*own=e;return;} // a plain position, no stage
 byte|=pos;} // a worker keeps its stage there
 atomicCAS(&dst->grid,0ull,launch());
 atomicMin(reinterpret_cast<U*>(&dst->error),(U(byte)<<32)|unsigned(code));}
};
static_assert(sizeof(Report)==72);
constexpr int Special=100; // stops a plain frontend run on such a source
// heads[j] is the token of the j-th declaration keyword, in source order. Operations
// nested in a service or layer are stored complemented.
struct Source{
 // Workers copy it to their stack, so the pointers come first and nothing is lost to padding.
 char*s; Token*t; Report*r; int*heads;
 int*files; // first byte of each input file
 int n,cap,nfiles;
 // A request continues behind what the server keeps: its text starts at byte `bytes`, its tokens
 // at `from` and its items at `base`. All positions count from the start of what is kept. Only the
 // frontend sees s and t moved to the request, and n as its length.
 int base=0,from=0,bytes=0;
 // Whether an earlier launch has failed.
 D bool halted(){
 U failed=cuda::atomic_ref<U,cuda::thread_scope_device>(r->grid).load(cuda::memory_order_relaxed);
 return failed&&failed!=Report::launch();}
 // A private stop flag keeps other declarations running even if scheduled later.
 // Copy immutable metadata only. Cursor and Lower copies share the private report.
 D bool worker(Report&local,bool copyEntry=true,int stage=Alone){
 if(stage){if(r->error&&r->pos>>StageShift<stage)return false;}
 else if(halted())return false;
 local.error=0;local.pos=stage<<StageShift;local.nt=r->nt;local.nf=r->nf;local.entry=copyEntry?r->entry:-1;
 local.shared=r;local.own=nullptr;r=&local;return true;}
 // Whether lane i, which counts from base, has a function in this launch. When that is only main,
 // lane 0 gets it.
 D bool mine(int&i,int part){
 if(part==Main)i=i==base?r->entry:-1;else if(part==Others&&i==r->entry)return false;
 return unsigned(i)<unsigned(r->nf);}
 D void error(int code,int pos){r->reduce(code,pos);}
 // i may be off by at most Before and After.
 D int k(int i){return t[i].k;}
 D void fail(int code,int i){error(code,k(i)?t[i].pos:n);}
 // The number of the keyword at token i, or 0.
 D int word(int i){if(k(i)!='a')return 0;int m=t[i].mate;return m<-1?-1-m:0;}
 D bool eq(int i,int w){return word(i)==w;}
 // The declaration that token i stands for, or -1.
 D static int meant(const Token&v){return v.mate<=DeclToken&&v.mate>TypeToken&&v.k=='a'?DeclToken-v.mate:-1;}
 D int meant(int i){return meant(t[i]);}
 D bool eq(int i,const char*p){
 if(!k(i))return false;
 auto a=t[i];for(int j=0;j<a.len;j++)if(!p[j]||p[j]!=s[a.pos+j])return false;
 return !p[a.len];}
 // One bit for the spelling of token name.
 D U mark(int name){return mark(t[name]);}
 D U mark(Token v){return 1ull<<((s[v.pos]*5+s[v.pos+v.len-1]*3+v.len)&63);}
 // The n bytes of text from `at`, 1 to 8 of them, the first one lowest. Reads whole aligned words, and
 // only such that hold one of these bytes, so never outside the allocation. One load per byte would
 // wait for each of them.
 D U text(int at,int n)const{
 U from=reinterpret_cast<U>(s+at);auto*w=reinterpret_cast<const U*>(from&~7ull);
 int skip=int(from&7)*8;U v=w[0]>>skip;
 if(skip+8*n>64)v|=w[1]<<(64-skip); // then skip is not 0
 return n<8?v&((1ull<<8*n)-1):v;}
 D bool same(int i,int j){
 if(!k(i)||!k(j)||t[i].len!=t[j].len)return false;
 int a=t[i].pos,b=t[j].pos;
 for(int left=t[i].len;left>0;left-=8,a+=8,b+=8){int n=min(left,8);if(text(a,n)!=text(b,n))return false;}
 return true;}
};
void frontend(Source,bool special);
// --profile: device stages timed by CUDA events, host phases by a clock. Idle otherwise.
struct Profile{
 bool on=false;size_t used=0;
 std::vector<cudaEvent_t> events;std::vector<const char*> names;
 std::chrono::steady_clock::time_point last;std::vector<std::pair<const char*,double>> hostMs;
 void start(){used=0;hostMs.clear();last=std::chrono::steady_clock::now();}
 void mark(const char*name){
 if(!on)return;
 if(used==events.size()){events.emplace_back();names.emplace_back();GPU(cudaEventCreate(&events.back()));}
 names[used]=name;GPU(cudaEventRecord(events[used++]));}
 // The next stage also counts what ran since the first mark.
 void retry(){used=on;}
 void host(const char*name){
 if(!on)return;auto now=std::chrono::steady_clock::now();
 hostMs.push_back({name,std::chrono::duration<double,std::milli>(now-last).count()});last=now;}
 void print(){
 if(!on)return;
 fprintf(stderr,"{\"host_ms\":{");
 for(size_t i=0;i<hostMs.size();i++)fprintf(stderr,"%s\"%s\":%.4f",i?",":"",hostMs[i].first,hostMs[i].second);
 fprintf(stderr,"},\"device_ms\":{");
 for(size_t i=1;i<used;i++){float ms=0;GPU(cudaEventElapsedTime(&ms,events[i-1],events[i]));
 fprintf(stderr,"%s\"%s\":%.4f",i>1?",":"",names[i],ms);}
 fprintf(stderr,"}}\n");}
};
inline Profile profile;
struct Buffer{
 void*data=nullptr;size_t cap=0;
 // Running out of device memory fails one request, not the server.
 template<typename T> T*get(size_t n){
 if(n*sizeof(T)>cap){
 if(data)GPU(cudaFree(data));
 data=nullptr;cap=0;size_t want=n*sizeof(T);
 cudaError_t e=cudaMalloc(&data,want);
 if(e==cudaErrorMemoryAllocation){cudaGetLastError();data=nullptr;throw std::bad_alloc();}
 GPU(e);cap=want;}
 return (T*)data;}
 // The same, but the first keep elements survive.
 template<typename T> T*grow(size_t n,size_t keep){
 if(!keep||n*sizeof(T)<=cap)return get<T>(n);
 Buffer next;next.get<T>(n+n/4);
 GPU(cudaMemcpy(next.data,data,keep*sizeof(T),cudaMemcpyDeviceToDevice));
 GPU(cudaFree(data));*this=next;return (T*)data;}
};
// The frontend is done with its scratch before function bodies need theirs.
inline Buffer scratch;
