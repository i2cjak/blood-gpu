#include "common.cuh"
#include "literals.cuh"
// A translation unit of its own, so that the interpreter neither enlarges nor changes the code of the
// stages in compiler.cu. The headers below bring kernels of those stages: as templates that nobody
// instantiates they are not compiled here a second time. Their functions are inline here, or the host
// stubs of both units would clash in the link. A host function that launches such a kernel would
// instantiate it, so the headers leave those functions out under KERNELS_ELSEWHERE.
#define KERNELS_ELSEWHERE
#undef KERNEL
#undef D
#define D inline __device__
#undef __forceinline__
#define __forceinline__ __attribute__((always_inline))
#define KERNEL template<int=0> __global__
#include "tree.cuh"
#include "traits.cuh"
#include "lower.cuh"
#include "parse.cuh"
#include "reach.cuh"
#undef KERNEL
#define KERNEL __global__
#include "derive_fast.cuh"

constexpr U ItemCode=0x17e3ull<<32; // an item in the place of the address of its code
constexpr U ClosureCode=0x17e4ull<<48; // and an operation of an item, item<<24 | operation
constexpr U StdMetaSpace=spaceOf("std.meta");
D constexpr bool unknown(U v){return v>>32==DeriveUnknown>>32;}

// Resolves a dotted path [start..last] (inclusive) in @derive/@deriver to a declaration index, or -1.
D __noinline__ int findDerivePath(Job&g,int start,int last){
 if(start==last)return g.find(last);
 U space=0;
 for(int p=start;p<last;p+=2)space=Names::extend(g,space,p);
 int j=g.entry(last,0,space);
 if(j<0&&g.home){
  U rel=g.home;
  for(int p=start;p<last;p+=2)rel=Names::extend(g,rel,p);
  j=g.entry(last,0,rel);}
 return j;}

// The functions of its target that the @deriver of a trait says it writes besides the impl, as in
// outputs: ["fn {T}.parse"]. Returns how many, and the token of the text of number want in text.
D __noinline__ int outputsOf(Job&g,int trait,int want,int&text){
 int m=g.d[trait].io,end=g.t[m].mate,n=0;text=0;
 for(int z=m+1;z<end;z++){
  if(g.k(z)=='('){z=g.t[z].mate;continue;}
  if(g.k(z)!='[')continue;
  int stop=g.t[z].mate;
  if(g.k(z-1)==':'&&g.eq(z-2,"outputs"))for(int q=z+1;q<stop;q++){
   Token t=g.t[q];
   if(t.k!=Text||t.len<8)continue;
   const char*s=g.s+t.pos,*head="fn {T}.";bool is=true;
   for(int k=0;k<7;k++)is&=s[k]==head[k];
   if(is&&n++==want)text=q;}
  z=stop;}
 return n;}

D unsigned textHash(const Job&g,int x){
 unsigned h=2166136261u;const Token&t=g.t[x];
 for(int k=0;k<t.len;k++)h=(h^(unsigned char)g.s[t.pos+k])*16777619u;
 return h;}
// Validates custom @derive(...) entries and either counts per-item needs (tasks==nullptr)
// or fills DeriveTasks in deterministic source order using prefix-summed bases (tasks!=nullptr).
// idx is the place of item i in needOrBase. borrowed: a type of the library, see markBorrowed.
D __noinline__ void prepareDerive(Job&g,int i,int idx,DeriveTask*tasks,int*needOrBase,bool checking,bool borrowed){
 Decl&d=g.d[i];
 if(!tasks){needOrBase[3*idx]=0;needOrBase[3*idx+1]=0;needOrBase[3*idx+2]=0;}
 if((d.tag!=Struct&&d.tag!=Enum)||!d.io)return;
 g.enter(i);
 int m=d.io,end=g.t[m].mate;
 int nTasks=0,nSlots=0,nOps=0;
 int tBase=tasks?needOrBase[3*idx]:0;
 int sBase=tasks?needOrBase[3*idx+1]:0;
 int oBase=tasks?needOrBase[3*idx+2]:0;
 bool next=true;
 for(int q=m+1;q<end;q++){
  if(!next&&g.k(q)==','){next=true;continue;}
  if(g.k(q)!='a'||!(next||g.line(q)))break;
  int start=q;
  while(g.k(q+1)=='.'&&g.k(q+2)=='a')q+=2;
  // As ownDerives() in traits.cuh has it.
  int tr=findDerivePath(g,start,q);
  bool builtin=derived(g,q)&&(g.eq(q,"Copy")&&q==start||tr<0&&(q==start||g.eq(start,W("std")))||tr>=0&&g.d[tr].tag==Trait&&g.d[tr].space==StdSpace);
  if(!builtin){
   // Without std loaded, its names cannot be looked up.
   bool absent=!g.names.library()&&(q==start?g.eq(q,"Default"):g.eq(start,W("std")));
   if(tr<0){if(!borrowed&&!absent){g.fail(10,start);return;}next=false;continue;}
   if(g.d[tr].tag!=Trait||!g.d[tr].io){
    if(checking){g.fail(5,start);return;}
    next=false;continue;}
   int dm=g.d[tr].io,dend=g.t[dm].mate;
   if(dm+1<dend&&g.eq(dm+1,"expand_derives")){next=false;continue;}
   int ds=dm+1,de=ds;
   if(g.k(ds)!='a'){if(!borrowed)g.fail(3,ds);return;}
   while(de+2<dend&&g.k(de+1)=='.'&&g.k(de+2)=='a')de+=2;
   Job trJob=g;trJob.enter(tr);
   int fn=findDerivePath(trJob,ds,de);
   if(fn<0||g.d[fn].tag!=Fn){if(!borrowed)g.fail(10,ds);return;}
   if(!g.keeps()){
    int text,ops=g.d[tr].ops+outputsOf(g,tr,-1,text);
    if(tasks){
     tasks[tBase+nTasks]={i,tr,fn,start,sBase+nSlots,oBase+nOps};
     if(fn>=g.base)atomicOr(&g.d[fn].flags,DeriveHelper);}
    nTasks++;nSlots+=1+ops;nOps+=ops;}}
  next=false;}
 if(!tasks){needOrBase[3*idx]=nTasks;needOrBase[3*idx+1]=nSlots;needOrBase[3*idx+2]=nOps;}}
KERNEL void prepareDerives(Job g,DeriveTask*tasks,int*needOrBase,bool checking){
 WORK;
 prepareDerive(g,i,i-g.base,tasks,needOrBase,checking,false);}
KERNEL void prepareBorrowed(Job g,const Borrowed*list,int n,DeriveTask*tasks,int*needOrBase){
 INDEX;if(i>=n)return;
 Report localReport;if(!g.worker(localReport))return;
 prepareDerive(g,list[i].decl,i,tasks,needOrBase,false,true);}

// The library is kept without what the derives of its types write: that would cost every start of the compiler,
// and hardly a program needs any. One with derives of its own may, for a field. So it also runs those of each
// library type that its text names, and of the types in the fields of those.
KERNEL void listBorrowed(Job g,Borrowed*list,int*count){
 INDEX;if(i>=g.base)return;
 const Decl&d=g.d[i];
 if((d.tag!=Struct&&d.tag!=Enum)||!d.io||d.generics||d.failure)return;
 const int at=atomicAdd(count,1);
 if(at<MaxBorrowed)list[at]={i,0,textHash(g,d.name)};}
KERNEL void nameBorrowed(Job g,Borrowed*list,int n,int from,int to){
 const int x=from+blockIdx.x*blockDim.x+threadIdx.x;
 if(x>=to||g.k(x)!='a'||g.word(x))return;
 const unsigned h=textHash(g,x);
 for(int k=0;k<n;k++)if(list[k].hash==h&&g.same(x,g.d[list[k].decl].name))list[k].used=1;}
KERNEL void reachBorrowed(Job g,Borrowed*list,int n,int*changed){
 INDEX;if(i>=n||list[i].used)return;
 for(int k=0;k<n;k++){
  if(!list[k].used)continue;
  const Decl&d=g.d[list[k].decl];
  const int parts=d.tag==Struct?d.count:d.arity;
  for(int j=0;j<parts;j++){
   int todo[16],m=0;todo[m++]=d.tag==Struct?d.types[j]:d.params[j];
   while(m){
    const int ty=todo[--m],kind=g.types.kind(ty);
    if(ty==Named+list[i].decl){list[i].used=1;*changed=1;return;}
    if(!kind||kind==SimdOf||m>14)continue;
    todo[m++]=g.types.a(ty);if(kind!=ArrayOf&&g.types.b(ty))todo[m++]=g.types.b(ty);}}}}

// Installs synthetic Impl + ImplOp Decl slots after signatures() has run on original items.
// From token names on lie three for each of them.
KERNEL void installDeriveDecls(Job g,const DeriveTask*tasks,int nTasks,int origNf,int names){
 INDEX;if(g.r->error||i>=nTasks)return;
 DeriveTask tk=tasks[i];
 Decl&tgt=g.d[tk.target],&tr=g.d[tk.trait];
 int implIdx=origNf+tk.implSlot;
 Decl&im=g.d[implIdx];
 im={};
 im.tag=Impl;im.owner=-1;im.home=tk.trait;im.ops=tr.ops;
 im.name=tgt.name;im.begin=tgt.begin;im.end=tgt.end;im.file=tgt.file;
 im.space=tgt.space;im.inside=tgt.inside;im.types[0]=Named+tk.target;
 implant(g,implHash(outer(g.types,Named+tk.target),tk.trait),implIdx);
 int substArgs[MaxFields]={};substArgs[MaxFields-1]=Named+tk.target;
 for(int k=1;k<=tr.ops;k++){
  int opIdx=implIdx+k;
  Decl&sig=g.d[tk.trait+k],&op=g.d[opIdx];
  op={};
  op.tag=Fn;op.owner=implIdx;op.home=tk.trait;op.slot=k-1;
  op.name=sig.name;op.begin=tgt.begin;op.end=tgt.end;op.file=tgt.file;
  op.space=tgt.space;op.inside=tgt.inside;
  op.count=sig.count;op.muts=sig.muts;op.moves=sig.moves;op.views=sig.views;
  op.fails=sig.fails;op.fallible=sig.fallible;op.needs=sig.needs;op.io=sig.io;
  for(int j=0;j<sig.needs;j++)op.need[j]=sig.need[j];
  op.ret=g.types.subst(sig.ret,substArgs);
  for(int j=0;j<sig.count;j++){
   op.fields[j]=sig.fields[j];
   op.types[j]=g.types.subst(sig.types[j],substArgs);}
  implant(g,implHash(outer(g.types,Named+tk.target),Names::hash(g,sig.name)),opIdx);
  g.f[opIdx]={};}
 // Its other functions get their signature with their code.
 int text,outs=outputsOf(g,tk.trait,-1,text);
 for(int e=0;e<outs;e++){
  int id=implIdx+tr.ops+1+e,name=names+3*(tk.opBase+tr.ops+e)+1;
  outputsOf(g,tk.trait,e,text);
  Token*z=(Token*)g.t+name;const Token from=g.t[text];
  z[-1]={from.pos+6,1,'.',-1};z[0]={from.pos+7,from.len-7,'a',-1};z[1]={from.pos+from.len,0,0,-1};
  Decl&op=g.d[id];
  op={};
  op.tag=Fn;op.owner=-1;op.ret=Unit;
  op.name=tgt.name;op.member=name;op.begin=tgt.begin;op.end=tgt.end;op.file=tgt.file;
  op.space=tgt.space;op.inside=tgt.inside;op.where=tgt.where;
  g.f[id]={};
  for(unsigned p=Names::hash(g,op.name,name,op.space);;p++){
   int*slot=g.names.slot+(p&g.names.mask),old=atomicCAS(slot,-1,id);
   if(old<0)break;
   if(g.named(old,op.name,name,op.space)){g.fail(7,tk.token);return;}}}}

// Marks request-local helper functions transitively called by any DeriveHelper function.
KERNEL void markDeriverHelpers(Job g,int origNf,int*changed,int*quoteFlag,int markStdMeta){
 INDEX+g.base;if(g.r->error||i>=origNf)return;
 Decl&d=g.d[i];
 if(markStdMeta&&d.tag==Fn&&d.space==StdMetaSpace&&!(d.flags&DeriveHelper)){
  atomicOr(&d.flags,DeriveHelper);*changed=1;}
 if(!(d.flags&DeriveHelper)||!d.code())return;
 g.enter(i);
 Function&f=g.f[i];
 for(int j=1;j<=f.nn;j++){
  Node&v=f.tree[j];
  int dest=-1;
  if(v.op==Call){
   int q=v.pos;
   if(g.k(q-1)=='.'&&g.k(q-2)=='a'){
    int s=q;while(g.k(s-1)=='.'&&g.k(s-2)=='a')s-=2;
    dest=findDerivePath(g,s,q);}
   else if(v.b<=0)dest=g.find(q);}
  else if(v.op==Var)dest=g.find(v.pos);
  else if(v.op==Member&&g.k(v.pos-1)=='.'&&g.k(v.pos-2)=='a'){
   int s=v.pos;while(g.k(s-1)=='.'&&g.k(s-2)=='a')s-=2;
   dest=findDerivePath(g,s,v.pos);}
  else if(v.op==Quote&&!*quoteFlag)atomicOr(quoteFlag,1);
  if(dest>=g.base&&dest<origNf&&g.d[dest].tag==(v.op==Call?Fn:Const)&&!(g.d[dest].flags&DeriveHelper)){
   atomicOr(&g.d[dest].flags,DeriveHelper);*changed=1;}}}

// ---- GPU-resident Blood IR VM for @deriver execution ----

// top: where the next frame goes once this one is gone. heap: how much was used when the call
// began, or INT_MAX where nothing is given back.
struct VmFrame{int fn,ip,fp,retSp,top;bool localSub;int heap;int code;}; // code: where its instructions of derive_fast.cuh begin, plus 1

D void msgPut(char*dst,int&at,int cap,const char*s,int len){
 for(int k=0;k<len&&at+1<cap;k++)dst[at++]=s[k];
 dst[at]=0;}
D void msgPutStr(char*dst,int&at,int cap,const char*s){
 while(*s&&at+1<cap)dst[at++]=*s++;
 dst[at]=0;}
D void msgPutU(char*dst,int&at,int cap,U v){
 char tmp[24];int n=0;
 do{tmp[n++]=char('0'+(v%10));v/=10;}while(v&&n<24);
 while(n>0&&at+1<cap)dst[at++]=tmp[--n];
 dst[at]=0;}

// In a key of defKeys: not the refined type itself but whether a value keeps its rule.
constexpr U HoldsKey=1ull<<40;
// What DeriveVm::meaning says of the functions that DeriveVm::native stands for. tests/deriver_memory.py compares
// both. After a change of std: read what changed, then take the new values from a build with -DDERIVE_TRACE.
constexpr U LenMeaning=0x111b48d798bdd41cull,ViewMeaning=0xfb31512f0a09a7adull,IndexMeaning=0x4e79a8e12a5caf0cull;
constexpr int MeaningItems=64;
// The memory of a task: first the stack and the locals, then the frames, all three only while the task waits, then the
// heap. While it runs they are in shared memory, as steps read what the one before has just written.
constexpr int VmStack=1024,VmLocals=2048;
constexpr size_t VmHeapAt=(VmStack+VmLocals)*8+DeriveMaxCallDepth*sizeof(VmFrame),VmHeapBytes=DeriveHeapPerTask-VmHeapAt;
static_assert(VmHeapAt%8==0);
// The text of a literal as x86.cuh writes it: escapes and $$ decoded, indentation dropped, as a
// length and that many bytes at p. It never has more bytes than in the source.
D __noinline__ void decodeLiteral(const char*s,int a,U val,char*p){
 int end=a+int(val),n=0;
 for(int z=a;z<end;z++){
  if(z>0&&s[z-1]=='\n'){
   int skip=int(val>>40);while(skip--&&z<end&&(s[z]==' '||s[z]=='\t'))z++;
   if(z>=end)break;}
  char c=s[z];
  if(!(val&RawBytes)){
   if(c=='\\'){
    int v=0,next=literal::escape(s,z,end,v);if(next>0)z=next-1;
    if(v>=128){
     int more=v<2048?1:v<65536?2:3;p[8+n++]=char((more==1?192:more==2?224:240)|v>>6*more);
     while(more--)p[8+n++]=char(128|(v>>6*more&63));
     continue;}
    c=char(v);}
   else if(c=='$'&&z+1<end&&s[z+1]=='$')z++;}
  p[8+n++]=c;}
 *(U*)p=U(n);}
struct DeriveVm{
 Job g;
 int errTok,traitDecl,targetDecl;
 DeriveTaskErr*diag;
 U*stack;
 U*locals;
 VmFrame*frames;
 char*heap;
 size_t heapUsed,heapCap;
 int sp,fp,depth,steps,maxSteps;
 U errReg;
 bool failed;
 bool spoiled=false; // see writes
 int work=0;
 U base=stackAt(); // see copyOf
 const Fast*fast=nullptr;const int*fastOf=nullptr; // the instructions of quick, and where those of each function begin
 size_t fastBytes=0; // all of them, and the texts behind them
 U home=0; // the address that derivers see for the first of the locals: where they are while the task waits
 // Functions of std that derivers call most and that native() does in one step, once it met them.
 int lenFn=-1,viewFn=-1,indexFn=-1,met=0; // met: a bit for each that was looked at
 // While a schema is built: its types and definitions, and what they stand for here. Def.id and Ty.id
 // are places in them. Only defKeys is needed later, by the emitter.
 U defKeys=0,defRecs=0,tyKeys=0,tyRecs=0;
 U memo=0; // pairs of a constant that is computed once and the word that holds it
 int tyTok=0;
#ifdef DERIVE_TRACE
 // For each function its fast steps, its slow steps and the other work it did; then the slow steps by operation.
 unsigned*trace=nullptr;
 // Behind that the clocks and the number of: instructions of quick by their calculation, where their value goes
 // (32: a branch, 64: a return) and whether they read a field (128); from 256 on single steps by operation.
 static constexpr int ClockKinds=1280;
 U*clocks=nullptr,since=0;int kind=255;
 D void tick(int k){
  if(!clocks)return;
  const U now=clock64();
  if(since){clocks[2*kind]+=now-since;clocks[2*kind+1]++;}
  since=clock64();kind=k;}
 D void showTrace(){
  U all=0;for(int k=0;k<ClockKinds;k++)all+=clocks[2*k];
  printf("trace clocks %llu\n",(unsigned long long)all);
  for(int n=0;n<45;n++){
   int top=0;for(int k=0;k<ClockKinds;k++)if(clocks[2*k]>clocks[2*top])top=k;
   const U c=clocks[2*top],m=clocks[2*top+1];if(!c)break;
   printf("trace clock kind %d share %.1f times %llu each %llu\n",top,100.0*double(c)/double(all),(unsigned long long)m,(unsigned long long)(c/max(m,U(1))));
   clocks[2*top]=0;}
  const int nf=g.r->nf;
  unsigned sum[3]={};for(int k=0;k<nf*3;k++)sum[k%3]+=trace[k];
  printf("trace total fast %u slow %u other %u\n",sum[0],sum[1],sum[2]);
  for(int n=0;n<40;n++){
   int top=0;unsigned most=0;
   for(int k=0;k<nf;k++){unsigned v=trace[k*3]+trace[k*3+1]+trace[k*3+2];if(v>most){most=v;top=k;}}
   if(!most)break;
   char name[48];const Token&t=g.t[g.d[top].name];int len=min(t.len,47);
   for(int k=0;k<len;k++)name[k]=g.s[t.pos+k];
   name[len]=0;
   printf("trace fn %d %s fast %u slow %u other %u\n",top,name,trace[top*3],trace[top*3+1],trace[top*3+2]);
   trace[top*3]=trace[top*3+1]=trace[top*3+2]=0;}
  for(int k=0;k<1024;k++)if(trace[nf*3+k]>200)printf("trace op %d slow %u\n",k,trace[nf*3+k]);}
#endif

 D void charge(U n){work+=int(n/WorkWords);}

 D __noinline__ void notePrefix(int&at){
  at=0;diag->msg[0]=0;
  msgPutStr(diag->msg,at,256,"derive ");
  Token tt=g.t[g.d[traitDecl].name];
  msgPut(diag->msg,at,256,g.s+tt.pos,tt.len);
  msgPutStr(diag->msg,at,256," on ");
  Token tg=g.t[g.d[targetDecl].name];
  msgPut(diag->msg,at,256,g.s+tg.pos,tg.len);}
 D __noinline__ void trapMsg(int code,const char*why,U lim=0){
  if(!failed){
   failed=true;
   if(diag){
    diag->pos=g.t[errTok].pos;diag->code=code;
    int at=0;notePrefix(at);
    msgPutStr(diag->msg,at,256," ");
    msgPutStr(diag->msg,at,256,why);
    if(lim){msgPutStr(diag->msg,at,256," (");msgPutU(diag->msg,at,256,lim);msgPutStr(diag->msg,at,256,")");}}}}
 D __noinline__ void trapRefuse(U fieldPtr,U reasonPtr){
  if(!failed){
   failed=true;
   if(diag){
    diag->pos=g.t[errTok].pos;diag->code=DeriveRefused;
    int at=0;notePrefix(at);
    msgPutStr(diag->msg,at,256," refused");
    if(fieldPtr&&*(const U*)fieldPtr>0){
     msgPutStr(diag->msg,at,256," (");
     msgPut(diag->msg,at,256,(const char*)fieldPtr+8,int(*(const U*)fieldPtr));
     msgPutStr(diag->msg,at,256,")");}
    if(reasonPtr&&*(const U*)reasonPtr>0){
     msgPutStr(diag->msg,at,256,": ");
     msgPut(diag->msg,at,256,(const char*)reasonPtr+8,int(*(const U*)reasonPtr));}}}}
 // Names the function and the operation that stopped.
 D __noinline__ void trap(int code=8){
  if(failed)return;
  char why[128];int at=0;
  msgPutStr(why,at,64,"stopped");
  if(depth>0&&depth<=DeriveMaxCallDepth){
   const VmFrame&fr=frames[depth-1];
   const Token&t=g.t[g.d[fr.fn].name];
   const Function&f=g.f[fr.fn];
   Op u=fr.ip>0&&fr.ip<=f.no?f.ir[fr.ip-1]:Op{};
   msgPutStr(why,at,64," in ");msgPut(why,at,96,g.s+t.pos,t.len);
   msgPutStr(why,at,112," at operation ");msgPutU(why,at,120,U(u.op));
   if(u.op==BufOp||u.op==RtOp||u.op==Invoke){msgPutStr(why,at,122,".");msgPutU(why,at,127,U(unsigned(u.a)));}}
  why[at<127?at:127]=0;
  trapMsg(code,why);}
 D void*alloc(size_t bytes){
  if(bytes<=heapCap)bytes=(bytes+7)&~size_t(7);
  if(bytes>heapCap-heapUsed){trapMsg(8,"exceeded heap limit",DeriveHeapPerTask);return nullptr;}
  void*p=heap+heapUsed;heapUsed+=bytes;charge(bytes/8);
  for(size_t k=0;k<bytes;k+=8)*(U*)((char*)p+k)=0;
  return p;}
 // Whether n words at v lie in this task's own heap. All records and lists do, so a value that is no reference
 // where one is due stops the deriver instead of the compiler.
 D bool held(U v,U n=1)const{
  U at=v-U(heap);
  return !(v&7)&&at<VmHeapBytes&&n<=(VmHeapBytes-at)/8;}
 // The place of a local for its address, or null.
 D U*localAt(U v)const{U at=v-home;return !(v&7)&at<VmLocals*8?locals+at/8:nullptr;}
 // v as the address of one word. Null for anything that is none, but what is unknown stays so.
 D U*ref(U v)const{U*p=localAt(v);return p?p:unknown(v)||held(v)?(U*)v:nullptr;}
 // v as a reference to a record or to a buffer's header, whole.
 D U*record(U v)const{return unknown(v)||(held(v)&&*(const U*)v<DeriveHeapPerTask/8&&held(v,*(const U*)v+1))?(U*)v:nullptr;}
 D U*header(U v)const{
  if(unknown(v))return (U*)v;
  if(!held(v,3))return nullptr;
  U*h=(U*)v;
  return h[1]<=h[2]&&(!h[2]||held(h[0],h[2]))?h:nullptr;}
 // v if it is a text, else 0. Those of literals are behind the instructions, see fillFast.
 D U textAt(U v)const{
  const U own=v-U(heap);const bool mine=own<VmHeapBytes;
  const U at=mine?own:v-U(fast),size=mine?VmHeapBytes:fastBytes;
  return !(v&7)&&at<size&&*(const U*)v<=size-8-at?v:0;}
 D void push(U v){
  if(sp>=VmStack){trapMsg(8,"exceeded VM stack limit",VmStack);return;}stack[sp++]=v;}
 // take moves a value, pop uses it.
 D U take(){if(sp<=0){trap(8);return 0;}return stack[--sp];}
 D U pop(){U v=take();if(unknown(v)){trapUnknown(v);return 0;}return v;}
 D __noinline__ void trapUnknown(U v){
  if(failed)return;
  const Token&t=g.t[int(v)];
  char why[96];int at=0;
  msgPutStr(why,at,64,"read a part of the schema that is not supported: ");
  msgPut(why,at,95,g.s+t.pos,t.len);why[at]=0;
  trapMsg(5,why);}

 // The work must not depend on where the program lies in memory, so its text counts as unaligned.
 D void copyBytes(char*dst,const char*src,U n){
  U k=0;
  const bool literal=U(src)-U(fast)<fastBytes;
  if((literal||(src>=heap&&src<heap+heapCap))&&!((U(dst-heap)|(literal?U(src)-U(fast):U(src-heap)))&7)){for(;k+8<=n;k+=8)*(U*)(dst+k)=*(const U*)(src+k);charge(n/8);}
  else charge(n);
  for(;k<n;k++)dst[k]=src[k];}
 // How many bytes at the start of both are equal, of n.
 D U equalBytes(const unsigned char*a,const unsigned char*b,U n){
  U k=0;
  bool words=!(((U)a|(U)b)&7);
  if(words)while(k+8<=n&&*(const U*)(a+k)==*(const U*)(b+k))k+=8;
  charge(words?k/8:0);
  U from=k;
  while(k<n&&a[k]==b[k])k++;
  charge(k-from);
  return k;}
 D U makeStr(const char*src,int len){
  char*p=(char*)alloc(8+size_t(len));if(!p)return 0;
  *(U*)p=U(len);
  copyBytes(p+8,src,U(len));
  return (U)p;}
 D __noinline__ U literalText(int a,U val){
  const int len=int(val);
  char*p=(char*)alloc(8+size_t(len));if(!p)return 0;
  charge(U(len));decodeLiteral(g.s,a,val,p);return (U)p;}
 // The RtOp on text that plans are made with, as x86_rt.cuh runs them.
 D __noinline__ void text(int op){
  U hi=op==RtStrSlice?pop():0;
  U y=op==RtStrWords||op==RtStrFromChar?0:pop(),x=pop();
  if(failed)return;
  if(op==RtStrFromChar){
   unsigned c=unsigned(x);if(c>0x10ffff||(c>=0xd800&&c<=0xdfff))c=0xfffd;
   char b[4];int n=0;
   if(c<128)b[n++]=char(c);
   else{
    int more=c<2048?1:c<65536?2:3;b[n++]=char((more==1?192:more==2?224:240)|c>>6*more);
    while(more--)b[n++]=char(128|(c>>6*more&63));}
   push(makeStr(b,n));return;}
  if(!(x=textAt(x))){trap(8);return;}
  U n=*(const U*)x;const unsigned char*p=(const unsigned char*)x+8;
  if(op==RtStrWords){
   U h=makeBuf(n);if(failed)return;
   U*hdr=(U*)h;hdr[1]=n;charge(n);for(U k=0;k<n;k++)((U*)hdr[0])[k]=p[k];
   push(h);return;}
  if(op==RtStrByte){if(y>=n){trap(8);return;}push(p[y]);return;}
  if(op==RtStrSlice){if(y>hi||hi>n||(y<n&&(p[y]&192)==128)||(hi<n&&(p[hi]&192)==128)){trap(8);return;}push(makeStr((const char*)p+y,int(hi-y)));return;}
  if(!(y=textAt(y))){trap(8);return;}
  U m=*(const U*)y;const unsigned char*q=(const unsigned char*)y+8;
  switch(op){
  case RtStrEq:case RtStrNe:case RtStrStartsWith:case RtStrEndsWith:{
   bool whole=op==RtStrEq||op==RtStrNe,same=whole?n==m:n>=m;
   const unsigned char*at=op==RtStrEndsWith&&same?p+(n-m):p;
   if(same)same=equalBytes(at,q,m)==m;
   push(same==(op!=RtStrNe));return;}
  case RtStrCmp:{
   U k=equalBytes(p,q,n<m?n:m);
   push(k<n&&k<m?(p[k]<q[k]?0:2):n<m?0:n==m?1:2);return;}}
  trap(5);}
 // v cut to the width of t, as a register holds it.
 D static U fit(int t,U v){
  return t==Byte?v&0xff:t==Num::U16?v&0xffff:t==Num::U32?v&0xffffffffull:
   t==Num::I8?U((long long)(signed char)v):t==Num::I16?U((long long)(short)v):
   t==Num::I32?U((long long)(int)v):v;}
 D static int bitsOf(int t){
  return t==Byte||t==Num::I8?8:t==Num::U16||t==Num::I16?16:t==Num::U32||t==Num::I32?32:64;}
 // Arithmetic of type t. Fails where compiled code traps.
 D __noinline__ U arith(int op,int t,U l,U r){
  bool sgn=isSigned(t),bad=false;
  U res=0;
  if(floating(t)){trap(5);return 0;}
  switch(op){
  case '+':res=l+r;bad=sgn?((l^res)&(r^res))>>63:res<l;break;
  case '-':res=l-r;bad=sgn?((l^r)&(l^res))>>63:l<r;break;
  case '*':res=l*r;bad=sgn?__mul64hi((long long)l,(long long)r)!=(long long)res>>63:__umul64hi(l,r)!=0;break;
  case '/':case '%':
   if(!r){trapMsg(DeriveRefused,"divided by zero");return 0;}
   if(sgn&&r==~0ull){res=0-l;bad=l==0-(1ull<<(bitsOf(t)-1));if(op=='%')res=0;}
   else if(sgn)res=op=='/'?U((long long)l/(long long)r):U((long long)l%(long long)r);
   else res=op=='/'?l/r:l%r;
   break;
  case Num::Shl:case Num::Shr:
   if(r>=U(bitsOf(t))){trapMsg(DeriveRefused,"shifted out of bounds");return 0;}
   return fit(t,op==Num::Shl?l<<r:sgn?U((long long)l>>r):l>>r);}
  if(bad||fit(t,res)!=res){trapMsg(DeriveRefused,"overflowed an integer");return 0;}
  return res;}
 // Num::Intrinsic on integers, as x86_numeric.cuh computes it. None of them traps.
 D __noinline__ U intrinsic(int t,int op){
  int b=bitsOf(t);
  U mask=b==64?~0ull:(1ull<<b)-1;
  U r=op==Num::WrapNeg||op>=Num::LeadingZeros?0:pop(),l=pop(),x=l&mask,c=r&U(b-1),v=0;
  if(floating(t)){trap(5);return 0;}
  switch(op){
  case Num::WrapAdd:v=l+r;break;
  case Num::WrapSub:v=l-r;break;
  case Num::WrapMul:v=l*r;break;
  case Num::WrapNeg:v=0-l;break;
  case Num::WrapShl:v=l<<c;break;
  case Num::WrapShr:v=isSigned(t)?U((long long)l>>c):l>>c;break;
  case Num::RotateLeft:v=c?x<<c|x>>(b-c):x;break;
  case Num::RotateRight:v=c?x>>c|x<<(b-c):x;break;
  case Num::LeadingZeros:return U(__clzll(x)-(64-b));
  case Num::TrailingZeros:return U(x?__ffsll(x)-1:b);
  case Num::Popcount:return U(__popcll(x));
  case Num::MulHi:if(b==64&&!isSigned(t))return __umul64hi(l,r);
  default:trap(5);return 0;}
  return fit(t,v);}
 // Vectors are records with a word for each lane, cut to its width. An operation with a destination writes there.
 D __noinline__ void vectors(int op,U meta){
  const int eb=max(1,int(meta>>8&15)),n=int(meta&255)/eb,bits=8*eb;
  const bool sign=meta>>12&1,flt=meta>>13&1,checked=(meta&SimdChecked)!=0;
  const U mask=bits==64?~0ull:(1ull<<bits)-1;
  auto wide=[&](U v){return sign&&bits<64?U((long long)(v<<(64-bits))>>(64-bits)):v&mask;};
  auto vec=[&](U v){const U*p=record(v);if(!p||unknown(v)||p[0]!=U(n)){trap(8);return (const U*)nullptr;}return p+1;};
  auto out=[&](U to)->U*{
   if(to){U*p=record(to);if(!p||unknown(to)||p[0]!=U(n)){trap(8);return nullptr;}if(!writes(p))return nullptr;push(to);return p+1;}
   U r=makeRec(n);if(failed)return nullptr;
   push(r);return (U*)r+1;};
  charge(n);
  switch(op){
  case SimdSplat:{U to=pop(),v=pop();U*r=out(to);if(r)for(int k=0;k<n;k++)r[k]=v&mask;return;}
  case SimdLoad:{
   U to=pop(),at=pop();const U*h=header(pop());
   if(!h||at>h[1]||U(n)>h[1]-at){trap(8);return;}
   U*r=out(to);if(r)for(int k=0;k<n;k++)r[k]=((const U*)h[0])[at+k]&mask;return;}
  case SimdStore:{
   U at=pop();const U*h=header(pop());const U*v=vec(pop());if(!v)return;
   if(!h||at>h[1]||U(n)>h[1]-at){trap(8);return;}
   if(!writes((const U*)h[0]+at))return;
   for(int k=0;k<n;k++)((U*)h[0])[at+k]=wide(v[k]);push(0);return;}
  case SimdEq:case SimdLtU8:{
   const U*r=vec(pop()),*l=r?vec(pop()):nullptr;if(!l)return;
   if(flt){trap(5);return;}
   U m=0;for(int k=0;k<n;k++)m|=U(op==SimdEq?l[k]==r[k]:sign?(long long)wide(l[k])<(long long)wide(r[k]):l[k]<r[k])<<k;
   push(m);return;}
  case SimdBitOr:case SimdBitXor:case SimdBitAnd:case SimdAddU8:case SimdSub:case SimdSwizzle:{
   U to=pop();const U*r=vec(pop()),*l=r?vec(pop()):nullptr;if(!l)return;
   if((op==SimdAddU8||op==SimdSub)&&(flt||(checked&&bits==64))){trap(5);return;}
   U v[64];
   for(int k=0;k<n;k++){
    if(op==SimdSwizzle)v[k]=r[k]<16?l[(k&~15)+int(r[k])]:0;
    else if(op==SimdAddU8||op==SimdSub){
     U x=op==SimdSub?wide(l[k])-wide(r[k]):wide(l[k])+wide(r[k]);
     if(checked&&wide(x)!=x){trapMsg(DeriveRefused,"overflowed an integer");return;}
     v[k]=x&mask;}
    else v[k]=op==SimdBitOr?l[k]|r[k]:op==SimdBitXor?l[k]^r[k]:l[k]&r[k];}
   if(U*p=out(to))for(int k=0;k<n;k++)p[k]=v[k];
   return;}
  case SimdNot:{U to=pop();const U*l=vec(pop());if(!l)return;U*p=out(to);if(p)for(int k=0;k<n;k++)p[k]=~l[k]&mask;return;}
  case SimdSelect:{
   U to=pop();const U*f=vec(pop()),*t=f?vec(pop()):nullptr;if(!t)return;
   U m=pop();U*p=out(to);if(p)for(int k=0;k<n;k++)p[k]=m>>k&1?t[k]:f[k];return;}
  case SimdToArray:case SimdFromArray:{
   U to=op==SimdFromArray?pop():0;const U*l=vec(pop());if(!l)return;
   U*p=out(to);if(p)for(int k=0;k<n;k++)p[k]=op==SimdFromArray?l[k]&mask:flt?l[k]:wide(l[k]);return;}
  case SimdLane:{U at=pop();const U*l=vec(pop());if(!l)return;if(at>=U(n)){trap(8);return;}push(flt?l[at]:wide(l[at]));return;}}
  trapMsg(5,"used a vector operation that is not supported");}
 D U makeTokStr(int tok){return makeStr(g.s+g.t[tok].pos,g.t[tok].len);}
 D U makeRec(int n){
  U*p=(U*)alloc(size_t(n+1)*8);if(!p)return 0;
  p[0]=U(n);return (U)p;}
 // A list of its own with the items of the Vec v.
 D U listOf(U v){
  const U*r=record(v),*h=r&&!unknown(v)&&r[0]==1?header(r[1]):nullptr;
  if(!h||unknown(U(h)))return v;
  const U b=makeBuf(h[1]),one=failed?0:makeRec(1);if(failed)return 0;
  U*to=(U*)b;charge(h[1]);
  for(U k=0;k<h[1];k++)((U*)to[0])[k]=((const U*)h[0])[k];
  to[1]=h[1];((U*)one)[1]=b;return one;}
 // Argument n of the type list. Then the type of a part of a declaration with these arguments.
 D __noinline__ int partOf(int ty,int list){
  if(!list||(ty<Param||(ty<Composite&&ty>=Param+MaxFields)))return ty;
  int args[MaxFields]={},n=0;
  for(;list&&n<MaxFields;list=g.types.b(list))args[n++]=g.types.a(list);
  return g.types.subst(ty,args);}
 // A copy of v that shares nothing with it that a deriver can write, as cloneDeep in lower_clone.cuh makes it,
 // without a step for each word. Schema entries stay shared, except that each list is a new one: most are cloned
 // to add to them, as std.meta.builder does with the types. See writes.
 D __noinline__ U copyOf(int ty,U v,int level=0){
  work+=2;
  for(int n=0;n<16&&ty>=Named&&ty<Named+g.r->nf&&g.d[ty-Named].tag==Refined;n++)ty=g.d[ty-Named].types[0];
  const int k=g.types.kind(ty);
  if(failed||unknown(v)||ty==Str||k==SimdOf)return v;
  const int decl=k==Instance?g.types.a(ty)-Named:!k&&ty>=Named&&ty<Named+g.r->nf?ty-Named:-1,list=k==Instance?g.types.b(ty):0;
  if(decl<0&&k!=BufOf&&k!=OptionOf&&k!=ResultOf&&k!=TupleOf&&k!=ArrayOf)return v;
  if(level>=DeriveMaxCallDepth||stackLow(base)){trapMsg(8,"exceeded call depth limit",DeriveMaxCallDepth);return 0;}
  if(k==BufOf){
   const U*h=header(v);if(!h){trap(8);return 0;}
   const U n=h[1],b=makeBuf(n);if(failed)return 0;
   U*to=(U*)*(U*)b;const U*from=(const U*)h[0];const int el=g.types.a(ty);
   charge(n);
   if(el==Str||(el>0&&el<Named&&!g.types.kind(el)))for(U j=0;j<n;j++)to[j]=from[j];
   else for(U j=0;j<n&&!failed;j++)to[j]=copyOf(el,from[j],level+1);
   ((U*)b)[1]=n;return b;}
  const Decl*d=decl>=0?&g.d[decl]:nullptr;
  if(d&&((d->tag!=Struct&&d->tag!=Enum)||(d->tag==Enum&&!d->arity)))return v;
  const bool isVec=d&&d->space==StdSpace&&d->tag==Struct&&g.eq(d->name,"Vec");
  if(shared(v)&&!isVec)return v;
  const U*from=record(v);
  if(!from){if((d&&d->tag==Enum)||k==OptionOf)return v;trap(8);return 0;}
  const U n=from[0],at=makeRec(int(n));if(failed)return 0;
  U*to=(U*)at;for(U j=1;j<=n;j++)to[j]=from[j];
  auto part=[&](U j,int of){if(j<=n&&!failed)to[j]=copyOf(of,to[j],level+1);};
  if(!d){
   if(k==ArrayOf){const int el=g.types.a(ty);if(el==Str||(el>0&&el<Named&&!g.types.kind(el)))return at;for(U j=1;j<=n;j++)part(j,el);}
   else if(k==TupleOf){U j=1;for(int z=g.types.a(ty);z>0;z=g.types.b(z))part(j++,g.types.a(z));}
   else if(n&&!unknown(to[1])){if(k==ResultOf)part(2,to[1]?g.types.b(ty):g.types.a(ty));else if(to[1])part(2,g.types.a(ty));}
   return at;}
  if(d->tag==Struct)for(int j=0;j<d->count;j++)part(U(j)+1,partOf(d->types[j],list));
  else if(n&&!unknown(to[1])&&to[1]<U(d->count)){
   const int tag=int(to[1]),w=d->width(tag);
   for(int j=0;j<w;j++)part(U(j)+2,partOf(d->params[d->types[tag]+j],list));}
  return at;}
 D U makeBuf(U cap){
  if(cap>DeriveHeapPerTask/8){trapMsg(8,"exceeded heap limit",DeriveHeapPerTask);return 0;}
  U*hdr=(U*)alloc(24);if(!hdr)return 0;
  U*data=cap?(U*)alloc(size_t(cap)*8):nullptr;
  if(cap&&!data)return 0;
  hdr[0]=(U)data;hdr[1]=0;hdr[2]=U(cap);
  return (U)hdr;}
 D void bufPush(U hPtr,U val){
  U*hdr=header(hPtr);if(!hdr){trap(8);return;}
  if(!writes(hdr)||!writes((const U*)hdr[0]))return;
  U len=hdr[1],cap=hdr[2];
  if(len>=cap){
   U ncap=cap?cap*2:4;
   U*nd=(U*)alloc(size_t(ncap)*8);if(!nd)return;
   U*od=(U*)hdr[0];
   charge(len);for(U k=0;k<len;k++)nd[k]=od[k];
   hdr[0]=(U)nd;hdr[2]=ncap;}
  ((U*)hdr[0])[len]=val;hdr[1]=len+1;}

 D bool strEqTok(U strPtr,int tok)const{
  if(!textAt(strPtr))return false;
  U len=*(const U*)strPtr;
  if(int(len)!=g.t[tok].len)return false;
  const char*a=(const char*)strPtr+8,*b=g.s+g.t[tok].pos;
  for(U k=0;k<len;k++)if(a[k]!=b[k])return false;
  return true;}
 D bool strEqLit(U strPtr,const char*lit)const{
  if(!textAt(strPtr))return false;
  U len=*(const U*)strPtr;
  const char*a=(const char*)strPtr+8;
  U k=0;while(lit[k]&&k<len&&a[k]==lit[k])k++;
  return k==len&&!lit[k];}

 D int findField(const Decl&d,const char*name){
  for(int k=0;k<d.count;k++)if(g.eq(d.fields[k],name))return k;
  return -1;}
 D int unwrapNominal(int ty){
  while(ty>=Open){
   int k=g.types.kind(ty);
   if(k==Instance)ty=g.types.a(ty);
   else break;}
  return ty>=Named&&ty<Open?ty-Named:-1;}
 D int vecElemNominal(int ty){
  if(ty>=Open){
   int k=g.types.kind(ty);
   if(k==BufOf||k==SliceOf)return unwrapNominal(g.types.a(ty));
   if(k==Instance){
    int args=g.types.b(ty);
    if(args&&g.types.kind(args)==Cons)return unwrapNominal(g.types.a(args));}}
  return -1;}
 D U wrapVec(int ty,U bufHdr){
  if(ty>=Open&&g.types.kind(ty)==Instance){U r=makeRec(1);if(r)((U*)r)[1]=bufHdr;return r;}
  return bufHdr;}
 D U unwrapVec(int ty,U v){
  if(unknown(v)){trapUnknown(v);return 0;}
  if(v&&ty>=Open&&g.types.kind(ty)==Instance)v=held(v,2)?((const U*)v)[1]:1;
  if(unknown(v)){trapUnknown(v);return 0;}
  if(v&&!header(v)){trapMsg(5,"returned a malformed plan");return 0;}
  return v;}

 // The first token of the declaration or member whose name or keyword is at j, with what stands before it.
 D int startOf(int j){
  while(j>0&&(g.eq(j-1,"pub")||g.eq(j-1,"priv")||g.eq(j-1,"linear")))j--;
  return attributesFrom(g,j);}
 // The keyword of declaration j. Source::heads knows only the items of the request.
 D int keywordOf(int j){int p=g.d[j].name;while(p>1&&g.k(p-1)=='.')p-=2;return p-1;}
 D int startOfDef(int j){return startOf(keywordOf(j));}
 // The lines of /// right above token x, joined by newlines.
 D __noinline__ U docAbove(int x){
  const char*s=g.s;int line=g.t[x].pos,from=line,len=0;
  auto start=[&](int z){while(z>0&&s[z-1]!='\n')z--;return z;};
  auto text=[&](int z){while(s[z]==' '||s[z]=='\t')z++;return s[z]=='/'&&s[z+1]=='/'&&s[z+2]=='/'&&s[z+3]!='/'?z+3+(s[z+3]==' '):-1;};
  auto end=[&](int z){while(s[z]&&s[z]!='\n')z++;while(s[z-1]=='\r')z--;return z;};
  line=start(line);
  for(int z=line;z>0;){
   z=start(z-1);int a=text(z);
   if(a<0)break;
   from=z;len+=max(end(z)-a,0)+1;}
  if(!len)return makeStr("",0);
  char*p=(char*)alloc(8+size_t(len));if(!p)return 0;
  int n=0;charge(U(len));
  for(int z=from;z<line;){
   int a=text(z),b=end(z);
   if(n)p[8+n++]='\n';
   for(;a<b;a++)p[8+n++]=s[a];
   while(s[z]!='\n')z++;
   z++;}
  *(U*)p=U(n);
  return (U)p;}
 // The token behind `key:` in the @deriver of a trait, or 0.
 D __noinline__ int deriverArg(int trait,const char*key){
  int p=keywordOf(trait);
  for(int q=startOfDef(trait);q<p;q++){
   if(g.k(q)!='@'||!g.eq(q+1,"deriver")||g.k(q+2)!='(')continue;
   int end=g.t[q+2].mate;
   for(int z=q+3;z<end;z++){
    if(g.k(z)=='['||g.k(z)=='('){z=g.t[z].mate;continue;}
    if(g.k(z+1)==':'&&g.eq(z,key))return z+2;}
   return 0;}
  return 0;}
 // What a path of names at x means to declaration from, or -1. last gets its last token.
 D int pathAt(int from,int x,int&last){
  last=x;
  while(g.k(last+1)=='.'&&g.k(last+2)=='a')last+=2;
  if(g.k(x)!='a')return -1;
  Job in=g;in.enter(from);
  return findDerivePath(in,x,last);}
 // A literal at x as a std.meta.Literal of type ty, or unknown.
 D __noinline__ U literalValue(const Decl&ld,int ty,int x){
  bool minus=g.k(x)=='-';if(minus)x++;
  U none_=DeriveUnknown|U(x);
  for(int n=0;n<8&&unwrapNominal(ty)>=0&&g.d[unwrapNominal(ty)].tag==Refined;n++)ty=g.d[unwrapNominal(ty)].types[0];
  if(ty==Bool){U r=variant(ld,"Bool");set(ld,r,"value",g.eq(x,"true"));return r;}
  if(ty==Str){
   U v=quotedAt(x);if(unknown(v))return v;
   U r=variant(ld,"Str");set(ld,r,"value",v);return r;}
  if(floating(ty))return floatAt(ld,ty,x,minus);
  int ends=0;U v=0;
  if(!integer(ty)||!wholeNumber(x,v,&ends))return none_;
  if(!ends){ // stays one without a type, whatever the field has
   U r=variant(ld,"Int");set(ld,r,"high",minus&&v?~0ull:0);set(ld,r,"low",minus?0-v:v);return r;}
  const Token&t=g.t[x];char name[4];int n=t.len-ends;
  if(n>3)return none_;
  for(int k=0;k<n;k++)name[k]=char(g.s[t.pos+ends+k]-(k?0:32));
  name[n]=0;
  U r=variant(ld,name);set(ld,r,"value",minus?0-v:v);return r;}
 // The float at x with its sign. Its token is a part behind those the schema knows, so that it is written as it was.
 D __noinline__ U floatAt(const Decl&ld,int ty,int x,bool minus){
  const Token t=g.t[x];const char*z=g.s+t.pos;
  U m=0;int digits=0,point=0,e=0,j=0;bool real=false,less=false;
  for(;j<t.len;j++){
   const char c=z[j];if(c=='_')continue;
   if(c=='.'&&!real){real=true;continue;}
   if(c<'0'||c>'9')break;
   if(digits+=m||c!='0';digits>19)return DeriveUnknown|U(x);
   m=m*10+U(c-'0');point+=real;}
  if(j<t.len&&(z[j]|32)=='e'){
   real=true;j++;
   if(j<t.len&&(z[j]=='-'||z[j]=='+'))less=z[j++]=='-';
   for(;j<t.len&&((z[j]>='0'&&z[j]<='9')||z[j]=='_');j++)if(z[j]!='_'&&e<100000)e=e*10+z[j]-'0';}
  const int as=j==t.len?0:scalarName(z+j,t.len-j);
  if((as&&as!=ty)||(!as&&(j<t.len||!real))||(as&&as!=F32&&as!=F64))return DeriveUnknown|U(x);
  U bits=decimalBits(m,(less?-e:e)-point,as==F32);
  if(minus&&as==F32)return DeriveUnknown|U(x);
  if(minus)bits|=1ull<<63;
  const int tag=findField(ld,as==F32?"F32":as?"F64":"Float");
  if(tag<0||ld.width(tag)!=1)return DeriveUnknown|U(x);
  U r=makeRec(3);if(failed)return 0;
  ((U*)r)[1]=U(tag);((U*)r)[2]=bits;((U*)r)[3]=U(x);return r;}
 // A whole number, decimal or hexadecimal. With ends also one that names its type, which starts at that byte of it.
 D bool wholeNumber(int x,U&v,int*ends=nullptr){
  if(g.k(x)!='0')return false;
  Token t=g.t[x];const char*s=g.s+t.pos;
  const int from=t.len>2&&s[0]=='0'&&s[1]=='x'?2:0,base=from?16:10;
  for(int z=from;z<t.len;z++){
   char c=s[z];if(c=='_')continue;
   int q=c>='0'&&c<='9'?c-'0':from&&c>='a'&&c<='f'?c-'a'+10:from&&c>='A'&&c<='F'?c-'A'+10:99;
   if(ends&&z>from&&(c=='u'||c=='i')){*ends=z;return true;}
   if(q==99||v>(~0ull-U(q))/U(base))return false;
   v=v*U(base)+U(q);}
  return t.len>from;}
 // The text in quotes at x, or unknown when it is not plain.
 D U quotedAt(int x){
  if(g.k(x)!='"'||g.t[x].len>1+2*(g.k(x+1)==Text&&g.t[x+1].mate==1))return DeriveUnknown|U(x);
  if(g.k(x+1)=='"')return makeStr("",0);
  if(g.k(x+1)!=Text||g.k(x+2)!='"'||g.t[x+1].mate>1)return DeriveUnknown|U(x);
  return literalText(g.t[x+1].pos,U(g.t[x+1].len)|(g.t[x+1].mate==1?RawBytes:0));}
 // The std.meta.AttrArg list of what stands before token j of declaration home: the arguments of the
 // attribute that belongs to the trait, or to the trait whose attributes it shares.
 D __noinline__ U attrList(int as,int j,int home){
  U b=makeBuf(0);if(failed)return 0;
  int el=vecElemNominal(as),last=0,owner=traitDecl,stop=j;
  if(el<0||g.d[el].tag!=Struct)return DeriveUnknown|U(j);
  const Decl&ad=g.d[el];
  int keyAt=findField(ad,"key"),valueAt=findField(ad,"value"),ve=valueAt<0?-1:unwrapNominal(ad.types[valueAt]);
  int from=startOf(j);
  if(from==j)return wrapVec(as,b);
  if(keyAt<0||ve<0||g.d[ve].tag!=Enum)return DeriveUnknown|U(j);
  if(int x=deriverArg(traitDecl,"attr_owner")){owner=pathAt(traitDecl,x,last);if(owner<0)return DeriveUnknown|U(j);}
  const Decl&av=g.d[ve];
  for(int q=from;q<stop&&!failed;q++){
   if(g.k(q)=='('){q=g.t[q].mate;continue;}
   if(g.k(q)!='@')continue;
   int by=pathAt(home,q+1,last);
   if(by!=owner)continue;
   if(g.k(last+1)!='('||g.line(last+1))continue;
   int ax=deriverArg(owner,"attrs"),sink=0,rules=ax?pathAt(owner,ax,sink):-1;
   int end=g.t[last+1].mate;
   for(int z=last+2;z<end&&!failed;){
    if(g.k(z)==','){z++;continue;}
    int key=z;U v=DeriveUnknown|U(key);
    if(g.k(key)!='a'){trapMsg(5,"has an attribute that is not supported");return 0;}
    int at=rules>=0&&g.d[rules].tag==Struct?memberAt(g.d[rules],key):-1;
    if(at<0){trapMsg(4,"has an attribute with an argument that its trait does not declare");return 0;}
    if(g.k(z+1)!=':'){v=variant(av,"Bool");set(av,v,"value",1);z++;}
    else{
     z+=2;int x=z;U num=0;
     if(g.eq(x,"true")||g.eq(x,"false")){v=variant(av,"Bool");set(av,v,"value",g.eq(x,"true"));z++;}
     else if(g.k(x)=='"'){
      U w=quotedAt(x);z=x+1;while(z<end&&g.k(z)!='"')z++;z++;
      if(!unknown(w)){v=variant(av,"Str");set(av,v,"value",w);}}
     else if(wholeNumber(x+(g.k(x)=='-'),num)){v=variant(av,"Int");set(av,v,"value",g.k(x)=='-'?0-num:num);z=x+1+(g.k(x)=='-');}
     else if(g.k(x)=='.'&&g.k(x+1)=='a'){v=variant(av,"Variant");set(av,v,"name",makeTokStr(x+1));z=x+2;}
     else if(g.k(x)=='a'){
      int f=pathAt(home,x,last);z=last+1;
      if(f>=0&&findField(av,"Fn")>=0){v=variant(av,"Fn");set(av,v,"def",defHandle(partTy(av,"Fn","def"),f));}}
     if(z<end&&g.k(z)!=','&&!g.line(z)){trapMsg(5,"has an attribute value that is not supported");return 0;}}
    int want=g.d[rules].types[at];if(g.types.kind(want)==OptionOf)want=g.types.a(want);
    if(!unknown(v)){
     int tag=int(((U*)v)[1]),x=av.fields[tag];
     if((want==Bool)!=g.eq(x,"Bool")||(want==Str)!=g.eq(x,"Str")||(integer(want)&&want!=Bool)!=g.eq(x,"Int")){
      trapMsg(4,"has an attribute with a value of another type than its trait declares");return 0;}}
    U rec=makeRec(ad.count);if(failed)return 0;
    for(int k=0;k<ad.count;k++)((U*)rec)[1+k]=DeriveUnknown|U(key);
    ((U*)rec)[1+keyAt]=makeTokStr(key);((U*)rec)[1+valueAt]=v;
    bufPush(b,rec);}
   q=end;}
  return wrapVec(as,b);}
 D int memberAt(const Decl&d,int tok){for(int k=0;k<d.count;k++)if(g.same(d.fields[k],tok))return k;return -1;}
 // The std.meta.Default of a field whose default value starts at token x, or 0 without one.
 D __noinline__ U defaultOf(const Decl&e,int ty,int x){
  if(!x)return variant(e,"Required");
  int y=x+(g.k(x)=='-'),ld=-1;
  if(int at=partTy(e,"Literal","value"))ld=unwrapNominal(at);
  bool word=g.eq(x,"true")||g.eq(x,"false"),plain=word||g.k(y)=='0'||g.k(x)=='"';
  if(!plain)return variant(e,"Computed");
  if(g.k(x)=='"')do y++;while(g.k(y)&&g.k(y)!='"');
  if(g.k(y+1)!=','&&g.k(y+1)!='}'&&g.k(y+1)!=')'&&!g.line(y+1))return variant(e,"Computed");
  U v=ld<0?DeriveUnknown|U(x):literalValue(g.d[ld],ty,x);
  U r=variant(e,"Literal");set(e,r,"value",v);return r;}
 // The element type of a list.
 D int elemTy(int ty){
  if(ty<Open)return 0;
  int k=g.types.kind(ty);
  return k==BufOf||k==SliceOf?g.types.a(ty):k==Instance&&g.types.b(ty)?g.types.a(g.types.b(ty)):0;}
 D U none(){return variant(g.d[OptionItem],"None");}
 // A value of an enum with this variant. Its parts are unknown until set gives them.
 D __noinline__ U variant(const Decl&e,const char*name){
  int tag=findField(e,name);
  if(tag<0){trapMsg(5,"needs a schema that is not supported");return 0;}
  if(!e.arity)return U(tag);
  int w=e.width(tag);
  U r=makeRec(1+w);if(failed)return 0;
  U*f=(U*)r;f[1]=U(tag);
  for(int k=0;k<w;k++)f[2+k]=DeriveUnknown|U(e.labels[e.types[tag]+k]?e.labels[e.types[tag]+k]:e.fields[tag]);
  return r;}
 // The place in params of the part lbl of a variant, or -1.
 D int partOf(const Decl&e,int tag,const char*lbl){
  for(int k=0;k<e.width(tag);k++){int at=e.types[tag]+k;if(e.labels[at]&&g.eq(e.labels[at],lbl))return at;}
  return -1;}
 D void set(const Decl&e,U r,const char*lbl,U v){
  if(failed)return;
  int tag=int(((U*)r)[1]),at=partOf(e,tag,lbl);
  if(at>=0)((U*)r)[2+at-e.types[tag]]=v;}
 D int partTy(const Decl&e,const char*name,const char*lbl){
  int tag=findField(e,name),at=tag<0?-1:partOf(e,tag,lbl);
  return at<0?0:e.params[at];}
 // The place of key in the table, which gets a new, still unknown entry for it if need be.
 D __noinline__ U place(U keys,U recs,U key){
  if(failed)return 0;
  U*h=(U*)keys,n=h[1];
  const U*k=(const U*)h[0];
  charge(n);
  for(U j=0;j<n;j++)if(k[j]==key)return j;
  bufPush(keys,key);bufPush(recs,DeriveUnknown|U(tyTok));
  return n;}
 D U tyHandle(int as,int ty){return makeHandle(as,place(tyKeys,tyRecs,U(ty)));}
 D U defHandle(int as,int decl){return makeHandle(as,place(defKeys,defRecs,U(decl)));}
 // A list of the types in a type list.
 D U tyList(int as,int l){
  U b=makeBuf(0);
  for(;l&&!failed;l=g.types.b(l))bufPush(b,tyHandle(elemTy(as),g.types.a(l)));
  return wrapVec(as,b);}
 // The TyNode of entry q. What has none here stays unknown.
 D __noinline__ void fillType(int nodeDecl,U q){
  int ty=int(((U*)*(U*)tyKeys)[q]);
  const Decl&e=g.d[nodeDecl];
  U r=0;
  int k=g.types.kind(ty);
  auto elem=[&](const char*name){r=variant(e,name);set(e,r,"elem",tyHandle(partTy(e,name,"elem"),g.types.a(ty)));};
  auto named=[&](int decl,int args){
   r=variant(e,"Named");
   set(e,r,"def",defHandle(partTy(e,"Named","def"),decl));
   set(e,r,"args",tyList(partTy(e,"Named","args"),args));};
  auto scalar=[&](const char*name,const char*lbl,int ty){
   r=variant(e,name);
   int sd=unwrapNominal(partTy(e,name,lbl)),n=0;if(sd<0)return;
   if(ty==Bool){set(e,r,lbl,variant(g.d[sd],"Bool"));return;}
   char text[4];int bits=widthOf(ty)*8;
   text[n++]=floating(ty)?'F':isSigned(ty)?'I':'U';
   if(bits>9)text[n++]=char('0'+bits/10);
   text[n++]=char('0'+bits%10);text[n]=0;
   set(e,r,lbl,variant(g.d[sd],text));};
  if(ty==Unit)r=variant(e,"Unit");
  else if(ty==Bool)r=variant(e,"Bool");
  else if(ty==Str)r=variant(e,"Str");
  else if(integer(ty)||floating(ty))scalar("Scalar","kind",ty);
  else if(ty==SelfType)r=variant(e,"SelfType");
  else if(ty>=Param&&ty<Param+MaxFields){r=variant(e,"Param");set(e,r,"index",U(ty-Param));}
  else if(ty>=Named&&ty<Open)named(ty-Named,0);
  else if(k==SliceOf)elem("Slice");
  else if(k==BufOf)elem("Buf");
  else if(k==ArrayOf){elem("Array");set(e,r,"len",U(g.types.b(ty)));}
  else if(k==SimdOf){scalar("Simd","lane",g.types.a(ty));set(e,r,"width",U(g.types.b(ty)));}
  else if(k==TupleOf){r=variant(e,"Tuple");set(e,r,"items",tyList(partTy(e,"Tuple","items"),g.types.a(ty)));}
  else if(k==Instance)named(g.types.a(ty)-Named,g.types.b(ty));
  else if(k==OptionOf||k==ResultOf){
   int l=k==ResultOf?g.types.make(Cons,g.types.b(ty)):0;
   named(k==OptionOf?OptionItem:ResultItem,g.types.make(Cons,g.types.a(ty),l));}
  if(!failed&&r)((U*)*(U*)tyRecs)[q]=r;}
 // The path that names a declaration from anywhere.
 D int pathText(int j,char*out,int cap){
  const Decl&d=g.d[j];
  int n=0;
  for(int part=0;part<2;part++){
   int last=part?d.name:d.where;
   if(!last)continue;
   int q=last;while(g.k(q-1)=='.'&&g.k(q-2)=='a')q-=2;
   for(;q<=last;q+=2){if(n)msgPut(out,n,cap,".",1);msgPut(out,n,cap,g.s+g.t[q].pos,g.t[q].len);}}
  if(d.member){msgPut(out,n,cap,".",1);msgPut(out,n,cap,g.s+g.t[d.member].pos,g.t[d.member].len);}
  return n;}
 D __noinline__ void fillDef(const Decl&di,U q){
  int j=int(((U*)*(U*)defKeys)[q]);
  const Decl&td=g.d[j];
  U one=makeRec(di.count);if(failed)return;
  U*df=(U*)one+1;
  for(int k=0;k<di.count&&!failed;k++){
   int x=di.fields[k],sh=unwrapNominal(di.types[k]);
   df[k]=DeriveUnknown|U(x);
   if(g.eq(x,"name"))df[k]=makeTokStr(td.member?td.member:td.name);
   else if(g.eq(x,"path")){char text[256];int n=pathText(j,text,256);if(n<255)df[k]=makeStr(text,n);}
   else if(g.eq(x,"has_origin"))df[k]=td.tag==Struct||td.tag==Enum||td.tag==Trait||td.tag==Const||td.tag==Service||td.tag==Refined;
   else if(g.eq(x,"doc"))df[k]=docAbove(startOfDef(j));
   // Blood names the arguments of a generic type where it is used, see fillType.
   else if(g.eq(x,"generic_path"))df[k]=makeStr("",0);
   else if(g.eq(x,"type_args"))df[k]=wrapVec(di.types[k],makeBuf(0));
   // The definitions that fields lead to can be the whole program. Far ones stay unknown.
   else if(g.eq(x,"shape")&&sh>=0&&g.d[sh].tag==Enum&&(q<2||(q<256&&heapUsed<heapCap/4)))df[k]=makeShape(g.d[sh],td,j);}
  if(!failed)((U*)*(U*)defRecs)[q]=one;}
 // The std.meta.Refined of type declaration j, or unknown.
 D __noinline__ U refinedBy(int as,int j){
  const Decl&d=g.d[j];
  if(as<0||g.d[as].tag!=Struct||d.types[0]>=Named)return DeriveUnknown|U(tyTok);
  const Decl&rd=g.d[as];
  U rec=makeRec(rd.count);if(failed)return 0;
  U*f=(U*)rec+1;
  for(int k=0;k<rd.count&&!failed;k++){
   int x=rd.fields[k],from=g.t[d.body].pos;const Token&last=g.t[d.end-1];
   f[k]=g.eq(x,"base")?tyHandle(rd.types[k],d.types[0]):g.eq(x,"name")?makeTokStr(d.name):
    g.eq(x,"rule")?makeStr(g.s+from,last.pos+last.len-from):
    g.eq(x,"holds")?makeHandle(rd.types[k],place(defKeys,defRecs,U(j)|HoldsKey)):DeriveUnknown|U(x);}
  return rec;}
 // That of a type as an Option of it, where as is the type of the Option.
 D U refinement(int as,int j){
  if(j<0||g.d[j].tag!=Refined)return none();
  U r=refinedBy(g.types.kind(as)==OptionOf?unwrapNominal(g.types.a(as)):-1,j);
  U o=makeRec(2);if(failed)return 0;
  ((U*)o)[1]=1;((U*)o)[2]=r;
  return o;}
 // One std.meta.Field. A field of a tuple variant has no name token and is numbered.
 D U makeField(const Decl&fd,int name,int at,U priv,int type,int given,int home){
  U rec=makeRec(fd.count);if(failed)return 0;
  U*f=(U*)rec+1;
  for(int j=0;j<fd.count&&!failed;j++){
   int x=fd.fields[j],nom=unwrapNominal(type);
   f[j]=DeriveUnknown|U(x);
   if(g.eq(x,"name")||g.eq(x,"born")){
    if(name)f[j]=makeTokStr(name);
    else{char c[3];int n=0;if(at>99){trap(8);return 0;}if(at>9)c[n++]=char('0'+at/10);c[n++]=char('0'+at%10);f[j]=makeStr(c,n);}}
   else if(g.eq(x,"private"))f[j]=priv;
   else if(g.eq(x,"ty"))f[j]=tyHandle(fd.types[j],type);
   else if(g.eq(x,"refined"))f[j]=refinement(fd.types[j],nom);
   else if(g.eq(x,"default")&&given>=0&&unwrapNominal(fd.types[j])>=0)f[j]=defaultOf(g.d[unwrapNominal(fd.types[j])],type,given);
   else if(g.eq(x,"doc"))f[j]=name?docAbove(startOf(name)):makeStr("",0);
   else if(g.eq(x,"attrs"))f[j]=name?attrList(fd.types[j],name,home):wrapVec(fd.types[j],makeBuf(0));}
  return rec;}
 // The first token of the default of the labelled payload field at token x, or 0.
 D int payloadDefault(int x){
  for(int z=x+1,angle=0;g.k(z);z++){
   int k=g.k(z);
   if(k=='('||k=='['||k=='{'){z=g.t[z].mate;continue;}
   if(k=='<')angle++;else if(k=='>')angle--;
   else if(k=='='&&!angle)return z+1;
   else if(k=='}'||k==')'||(k==','&&!angle))return 0;}
  return 0;}
 D U makeVariant(const Decl&vd,const Decl&td,int v,int home){
  U rec=makeRec(vd.count);if(failed)return 0;
  U*f=(U*)rec+1;
  int w=td.width(v),from=td.types[v];
  for(int j=0;j<vd.count&&!failed;j++){
   int x=vd.fields[j];
   if(g.eq(x,"name"))f[j]=makeTokStr(td.fields[v]);
   else if(g.eq(x,"private"))f[j]=(td.privs>>v)&1;
   else if(g.eq(x,"positional"))f[j]=w>0&&!td.labels[from];
   else if(g.eq(x,"attrs"))f[j]=attrList(vd.types[j],td.fields[v],home);
   else if(g.eq(x,"doc"))f[j]=docAbove(startOf(td.fields[v]));
   else if(g.eq(x,"fields")){
    int fd=vecElemNominal(vd.types[j]);
    U b=makeBuf(w);
    for(int k=0;k<w&&!failed;k++)
     bufPush(b,fd>=0&&g.d[fd].tag==Struct?makeField(g.d[fd],td.labels[from+k],k,DeriveUnknown|U(x),td.params[from+k],td.optional&&td.labels[from+k]?payloadDefault(td.labels[from+k]):0,home):DeriveUnknown|U(x));
    f[j]=wrapVec(vd.types[j],b);}
   else f[j]=DeriveUnknown|U(x);}
  return rec;}
 D U makeParam(const Decl&pd,const Decl&sg,int a){
  U rec=makeRec(pd.count);if(failed)return 0;
  U*f=(U*)rec+1;
  for(int j=0;j<pd.count&&!failed;j++){
   int x=pd.fields[j],nom=unwrapNominal(pd.types[j]),own=unwrapNominal(sg.types[a]);
   f[j]=DeriveUnknown|U(x);
   if(g.eq(x,"name"))f[j]=makeTokStr(sg.fields[a]);
   else if(g.eq(x,"ty"))f[j]=tyHandle(pd.types[j],sg.types[a]);
   else if(g.eq(x,"convention")&&nom>=0)f[j]=variant(g.d[nom],sg.moves>>a&1?"Move":sg.muts>>a&1?"Inout":"Read");
   else if(g.eq(x,"attrs"))f[j]=attrList(pd.types[j],sg.fields[a],int(&sg-g.d));
   else if(g.eq(x,"refined"))f[j]=refinement(pd.types[j],own);}
  return rec;}
 // The std.meta.FnSig of a function or an operation.
 D __noinline__ U makeSig(const Decl&fs,const Decl&sg){
  U rec=makeRec(fs.count);if(failed)return 0;
  U*f=(U*)rec+1;
  for(int j=0;j<fs.count&&!failed;j++){
   int x=fs.fields[j],as=fs.types[j],el=vecElemNominal(as);
   f[j]=DeriveUnknown|U(x);
   if(g.eq(x,"name"))f[j]=makeTokStr(sg.member?sg.member:sg.name);
   else if(g.eq(x,"return_type"))f[j]=tyHandle(as,sg.ret);
   else if(g.eq(x,"params")&&el>=0){
    U b=makeBuf(sg.count);
    for(int a=0;a<sg.count&&!failed;a++)bufPush(b,makeParam(g.d[el],sg,a));
    f[j]=wrapVec(as,b);}
   else if(g.eq(x,"fails")&&!sg.forwardRow){
    U b=makeBuf(0);
    for(int l=sg.fails;l&&!failed;l=g.types.b(l)){
     int e=unwrapNominal(g.types.a(l));
     bufPush(b,e>=0?defHandle(elemTy(as),e):DeriveUnknown|U(x));}
    f[j]=wrapVec(as,b);}
   else if(g.eq(x,"needs")&&!sg.needs)f[j]=wrapVec(as,makeBuf(0));
   else if(g.eq(x,"export_name")&&sg.tag==Sig&&!sg.intrinsic)f[j]=none();}
  return rec;}
 D __noinline__ U makeShape(const Decl&sh,const Decl&td,int decl){
  const char*kind=td.tag==Enum?"Enum":td.tag==Struct?"Struct":td.tag==Trait?"Trait":td.tag==Fn?"Fn":td.tag==Refined?"Refined":td.tag==Const?"Other":nullptr;
  if(!kind||findField(sh,kind)<0)return DeriveUnknown|U(tyTok);
  U r=variant(sh,kind);if(failed||!sh.arity)return r;
  int tag=int(((U*)r)[1]);
  for(int k=0;k<sh.width(tag)&&!failed;k++){
   int at=sh.types[tag]+k,x=sh.labels[at],ty=sh.params[at],el=vecElemNominal(ty),one=unwrapNominal(ty);
   U v=DeriveUnknown|U(x?x:sh.fields[tag]);
   if(!x)continue;
   if(td.tag==Trait&&g.eq(x,"fns")&&el>=0&&g.d[el].tag==Struct){
    U b=makeBuf(td.ops);
    for(int q=1;q<=td.ops&&!failed;q++)bufPush(b,makeSig(g.d[el],g.d[decl+q]));
    v=wrapVec(ty,b);}
   else if(td.tag==Refined&&g.eq(x,"refined"))v=refinedBy(one,decl);
   else if(td.tag==Fn&&g.eq(x,"sig")&&one>=0&&g.d[one].tag==Struct)v=makeSig(g.d[one],td);
   else if(td.tag!=Enum&&td.tag!=Struct)continue;
   else if(g.eq(x,"linear"))v=(td.flags&Linear)?1:0;
   else if(el>=0&&g.d[el].tag==Struct&&(g.eq(x,"variants")||g.eq(x,"fields"))){
    U b=makeBuf(td.count);
    for(int q=0;q<td.count&&!failed;q++)
     bufPush(b,td.tag==Enum?makeVariant(g.d[el],td,q,decl):makeField(g.d[el],td.fields[q],q,(td.privs>>q)&1,td.types[q],td.params[q],decl));
    v=wrapVec(ty,b);}
   if(!failed)((U*)r)[2+k]=v;}
  return r;}
 // Whether ty has an impl of a trait: 1 or 0, or -1 when that cannot be told here.
 D __noinline__ int implements(int trait,int ty,int depth=0){
  if(ty>=Param&&ty<Param+MaxFields)return 0;
  if(depth>8)return -1;
  int j=implOf(g,trait,ty);
  if(j<0)return trait==EqTrait||trait==OrdTrait||trait==CloneTrait?-1:0;
  const Decl&im=g.d[j];
  int args[MaxFields]={};
  if(!g.types.unify(im.types[0],ty,args))return 0;
  for(int b=0;b<im.bounds;b++){
   int want=g.types.a(im.bound[b])-Named,l=g.types.b(im.bound[b]);
   int on=g.types.subst(g.types.a(l),args);
   int r=want==CloneTrait&&(integer(on)||floating(on)||on==Bool)?1:implements(want,on,depth+1);
   if(r<1)return r;}
  return 1;}
 // The definitions that the trait's @deriver lists under uses. One that is not found stays unknown.
 D __noinline__ void makeUses(int as,int trait,U b,int x){
  int p=keywordOf(trait);
  while(p>0&&(g.eq(p-1,"pub")||g.eq(p-1,"priv")))p--;
  Job in=g;in.enter(trait);
  for(int q=attributesFrom(g,p);q<p;q++){
   if(g.k(q)!='@'||!g.eq(q+1,"deriver")||g.k(q+2)!='(')continue;
   int end=g.t[q+2].mate;
   for(int z=q+3;z<end;z++){
    if(g.k(z)=='('||(g.k(z)=='['&&!(g.k(z-1)==':'&&g.eq(z-2,"uses")))){z=g.t[z].mate;continue;}
    if(g.k(z)!='[')continue;
    for(int from=z+1;from<g.t[z].mate&&!failed;){
     int last=from;
     while(g.k(last+1)=='.'&&g.k(last+2)=='a')last+=2;
     int j=g.k(from)=='a'?findDerivePath(in,from,last):-1;
     if(j<0&&last>from){ // an operation of a type
      U space=0;
      for(int s=from;s<last-2;s+=2)space=Names::extend(g,space,s);
      j=in.entry(last-2,last,space);}
     bufPush(b,j>=0?defHandle(elemTy(as),j):DeriveUnknown|U(x));
     from=last+1;
     while(from<g.t[z].mate&&g.k(from)!=',')from=g.t[from].mate>from?g.t[from].mate+1:from+1;
     from++;}
    z=g.t[z].mate;}
   q=end;}}
 D U makeHandle(int ty,U id){
  int d=unwrapNominal(ty);
  if(d<0||g.d[d].tag!=Struct)return id;
  U r=makeRec(1);if(r)((U*)r)[1]=id;
  return r;}

 // The std.meta.Schema of a target, in the layout that deriverFn's parameter declares.
 // The N of an @align(N) among the attributes that end at token at, or 0.
 D U alignBefore(int at){
  if(g.eq(at,W("pub"))||g.eq(at,W("priv")))at--;
  while(at>1){
   int z=g.k(at)==')'?g.t[at].mate-1:at,s=z;
   if(g.k(z)!='a')return 0;
   while(g.k(s-1)=='.'&&g.k(s-2)=='a')s-=2;
   if(g.k(s-1)!='@')return 0;
   if(s==z&&g.eq(z,"align")&&at>z+1){
    int v=fieldAlignment(g,z+1);return v?U(v):DeriveUnknown|U(z);}
   at=s-2;}
  return 0;}
 // What is written about how definition j lies in memory. Others than structs and enums have nothing.
 D __noinline__ U makeLayout(int as,int j){
  const int id=unwrapNominal(as);
  if(id<0||g.d[id].tag!=Struct)return DeriveUnknown|U(g.d[j].name);
  const Decl&ld=g.d[id],&td=g.d[j];
  const int reprAt=findField(ld,"repr"),alignAt=findField(ld,"align"),fieldsAt=findField(ld,"fields");
  const int re=reprAt<0?-1:unwrapNominal(ld.types[reprAt]);
  if(re<0||alignAt<0||fieldsAt<0||g.d[re].tag!=Enum)return DeriveUnknown|U(td.name);
  const Decl&e=g.d[re];
  U one=makeRec(ld.count),repr=variant(e,"Default"),align=0,b=makeBuf(td.tag==Struct?td.count:0);
  if(failed)return 0;
  if(td.tag==Struct||td.tag==Enum){
   const int stop=keywordOf(j);
   for(int q=startOfDef(j);q<stop&&!failed;q++){
    if(g.k(q)=='('){q=g.t[q].mate;continue;}
    if(g.k(q)!='@'||g.k(q+2)!='(')continue;
    if(g.eq(q+1,"align")){if(!wholeNumber(q+3,align))align=DeriveUnknown|U(q+1);continue;}
    if(!g.eq(q+1,"repr"))continue;
    bool c=false,nopad=false,whole=false;int word=0;
    for(int z=q+3;z<g.t[q+2].mate;z++){
     if(g.k(z)==',')continue;
     if(g.eq(z,"C"))c=true;
     else if(g.eq(z,"nopad"))nopad=true;
     else if(g.eq(z,"transparent"))whole=true;
     else word=z;}
    if(word){
     const char*kind=c?"CInt":"Int";
     const int sd=unwrapNominal(partTy(e,kind,"int"));
     char name[4];int n=min(g.t[word].len,3);
     for(int k=0;k<n;k++)name[k]=g.s[g.t[word].pos+k];
     name[0]=n<2||name[1]<'0'||name[1]>'9'?0:name[0]=='u'?'U':name[0]=='i'?'I':0;name[n]=0; // not union
     repr=variant(e,kind);
     set(e,repr,"int",sd<0||!name[0]?DeriveUnknown|U(word):variant(g.d[sd],name));}
    else if(whole)repr=variant(e,"Transparent");
    else if(c){repr=variant(e,"C");set(e,repr,"nopad",nopad);}}
   if(td.tag==Struct)for(int k=0;k<td.count&&!failed;k++)bufPush(b,alignBefore(td.fields[k]-1));}
  if(failed)return 0;
  U*f=(U*)one+1;for(int k=0;k<ld.count;k++)f[k]=DeriveUnknown|U(ld.fields[k]);
  f[reprAt]=repr;f[alignAt]=align;f[fieldsAt]=wrapVec(ld.types[fieldsAt],b);
  return one;}
 D U buildSchema(int target,int trait,int schemaTy){
  int sDecl=unwrapNominal(schemaTy);
  if(sDecl<0||g.d[sDecl].tag!=Struct){trap(4);return 0;}
  const Decl&sd=g.d[sDecl];
  U rec=makeRec(sd.count);if(failed)return 0;
  U*rf=(U*)rec+1;
  int nodes=-1,infos=-1;
  for(int k=0;k<sd.count;k++){
   if(g.eq(sd.fields[k],"types")){nodes=vecElemNominal(sd.types[k]);tyTok=sd.fields[k];}
   if(g.eq(sd.fields[k],"defs"))infos=vecElemNominal(sd.types[k]);}
  if(infos<0||g.d[infos].tag!=Struct){trapMsg(5,"needs a schema that is not supported");return 0;}
  defKeys=makeBuf(4);defRecs=makeBuf(4);tyKeys=makeBuf(8);tyRecs=makeBuf(8);
  place(defKeys,defRecs,U(target));place(defKeys,defRecs,U(trait));
  U uses=makeBuf(0);
  for(int k=0;k<sd.count&&!failed;k++)if(g.eq(sd.fields[k],"uses"))makeUses(sd.types[k],trait,uses,sd.fields[k]);
  // A definition names types and a type definitions, until nothing new comes.
  for(U a=0,b=0;!failed&&(a<((U*)defKeys)[1]||b<((U*)tyKeys)[1]);){
   if(a<((U*)defKeys)[1])fillDef(g.d[infos],a++);
   else if(nodes>=0&&g.d[nodes].tag==Enum)fillType(nodes,b++);
   else b++;}
  for(int k=0;k<sd.count&&!failed;k++){
   int x=sd.fields[k],ty=sd.types[k];
   rf[k]=DeriveUnknown|U(x);
   if(g.eq(x,"target"))rf[k]=makeHandle(ty,0);
   else if(g.eq(x,"trait_def"))rf[k]=makeHandle(ty,1);
   else if(g.eq(x,"defs"))rf[k]=wrapVec(ty,defRecs);
   else if(g.eq(x,"types"))rf[k]=wrapVec(ty,tyRecs);
   else if(g.eq(x,"uses"))rf[k]=wrapVec(ty,uses);
   else if(g.eq(x,"implemented")){
    U b=makeBuf(0),n=((U*)tyKeys)[1];
    bool sure=true;
    for(U q=0;q<n&&sure&&!failed;q++){
     int has=implements(trait,int(((U*)*(U*)tyKeys)[q]));
     if(has>0)bufPush(b,makeHandle(elemTy(ty),q));
     sure=has>=0;}
    if(sure)rf[k]=wrapVec(ty,b);}
   else if(g.eq(x,"layouts")){
    const int el=elemTy(ty);
    U n=((U*)defKeys)[1],all=makeBuf(n);
    for(U q=0;q<n&&!failed;q++)bufPush(all,el?makeLayout(el,int(((U*)*(U*)defKeys)[q])):DeriveUnknown|U(x));
    rf[k]=wrapVec(ty,all);}
   else if(g.eq(x,"def_attrs")){
    int el=elemTy(ty);
    U n=((U*)defKeys)[1],all=makeBuf(n);
    for(U q=0;q<n&&!failed;q++){int h=int(((U*)*(U*)defKeys)[q]);bufPush(all,el?attrList(el,keywordOf(h),h):DeriveUnknown|U(x));}
    rf[k]=wrapVec(ty,all);}}
  return rec;}

 // The heap's first word says how much of it no return gives back: the schema, and constants, which are built once.
 D void keep(){*(U*)heap=heapUsed;}
 // The second word is where the schema ends, or 0. Derivers clone its entries only to read them, so a clone of
 // one is the entry itself. The first write to it stops the run, which starts again with real clones.
 D bool shared(U v)const{return v-U(heap)<((const U*)heap)[1];}
 D bool writes(const void*p){
  if(!shared(U(p)))return true;
  spoiled=failed=true;return false;}
 // Gives back what the call of fr made, where its signature says that only its result can refer to it. See
 // region.cuh, and regionEnd in x86_region.cuh for compiled code. Returns where the result is then.
 D U release(const VmFrame&fr,U v){
  const Decl&d=g.d[fr.fn];
  if(d.tag!=Fn||d.region<=RegionClean)return v;
  const int kind=d.region&3;
  const size_t to=max(size_t(fr.heap),size_t(*(const U*)heap));
  if(to>=heapUsed)return v;
  if(kind!=RegionFlat&&!unknown(v)){
   const U low=U(heap)+to;
   if(v>=low&&v<U(heap)+heapUsed){
    if(kind==RegionBytes?!textAt(v):!record(v))return v;
    const U n=kind==RegionBytes?(*(const U*)v+15)/8:*(const U*)v+1;
    charge(n);
    if(v>low)for(U k=0;k<n;k++)((U*)low)[k]=((const U*)v)[k];
    heapUsed=to+n*8;return low;}}
  heapUsed=to;return v;}
 D void initRun(int entryFn,U arg0,int&nextFp){
  depth=1;sp=0;fp=0;steps=0;errReg=0;
  frames[0]={entryFn,0,0,0,0,false,int(heapUsed)};
  keep();
  const Function&ef=g.f[entryFn];
  if(ef.nl>VmLocals){trapMsg(8,"exceeded local frame limit",VmLocals);return;}
  for(int k=0;k<ef.nl;k++)locals[k]=0;
  if(g.d[entryFn].count>=1)locals[0]=arg0;
  nextFp=ef.nl;}

 // A hash of all text that says what function j does: its own, that of every function its code names, of those that
 // they name and so on, and of the types in their signatures. 0 when that is too much. The order does not matter.
 D __noinline__ U meaning(int j){
  int seen[MeaningItems],n=0;U sum=0;bool full=false;
  auto add=[&](int q){
   if(q<0||q>=g.r->nf)return;
   for(int k=0;k<n;k++)if(seen[k]==q)return;
   if(n<MeaningItems)seen[n++]=q;else full=true;};
  auto type=[&](int ty){
   int todo[16],m=0;todo[m++]=ty;
   while(m){
    const int q=todo[--m],k=g.types.kind(q);
    if(!k){if(q>=Named&&q<Open)add(q-Named);continue;}
    if(k==SimdOf)continue;
    if(m>14){full=true;return;}
    todo[m++]=g.types.a(q);if(k!=ArrayOf&&g.types.b(q))todo[m++]=g.types.b(q);}};
  add(j);
  for(int i=0;i<n&&!full;i++){
   const Decl&d=g.d[seen[i]];
   U h=14695981039346656037ull;
   for(int z=d.begin;z<d.end;z++){const Token&t=g.t[z];for(int c=0;c<t.len;c++)h=(h^(unsigned char)g.s[t.pos+c])*1099511628211ull;h=(h^' ')*1099511628211ull;}
   sum+=h;
   if(d.tag==Fn){
    for(int k=0;k<d.count;k++)type(d.types[k]);
    type(d.ret);}
   const Function&f=g.f[seen[i]];
   for(int k=0;k<f.no;k++)if(externalRef(f.ir[k].op))add(f.ir[k].a);
   if(d.tag==Impl)for(int k=1;k<=d.ops;k++)add(seen[i]+k);}
  return full?0:sum;}
 // Whether function j is one of those.
 D __noinline__ void meet(int j){
  const Decl&d=g.d[j];
  auto is=[&](const char*of,const char*name){return of?d.member&&g.eq(d.name,of)&&g.eq(d.member,name):!d.member&&g.eq(d.name,name);};
  // native() does what these texts say. With others the function is run like any other.
  auto text=[&](U want){const U h=meaning(j);
#ifdef DERIVE_TRACE
   printf("trace meaning %s 0x%llx\n",d.space==StdMetaSpace?"Index":d.count==1?"Len":"View",(unsigned long long)h);
#endif
   return h==want;};
  if(d.space==StdMetaSpace){if(!(met&1)&&d.count==2&&is(nullptr,"attr_index")){met|=1;if(text(IndexMeaning))indexFn=j;}}
  else if(!(met&2)&&d.count==1&&is("Vec","len")){met|=2;if(text(LenMeaning))lenFn=j;}
  else if(!(met&4)&&d.count==2&&is("Vec","get_view")){met|=4;if(text(ViewMeaning))viewFn=j;}}
 // The result of such a function for the arguments at a. False where its own code has to say what happens.
 D __noinline__ bool native(int j,const U*a,U&out){
  const U*r=unknown(a[0])?nullptr:record(a[0]);
  if(!r||r[0]!=1||unknown(r[1]))return false;
  const U*h=header(r[1]);if(!h)return false;
  const U n=h[1];
  // Counted like the steps it takes the time of.
  work+=3;
  if(j==lenFn){out=n;return true;}
  if(unknown(a[1]))return false;
  U at=a[1];bool some=at<n;
  if(j==indexFn){
   const U key=textAt(a[1]);if(!key)return false;
   const U size=*(const U*)key;some=false;
   work+=int(3*n);
   for(U k=0;k<n;k++){
    const U e=((const U*)h[0])[k];const U*x=unknown(e)?nullptr:record(e);
    if(!x||x[0]!=2||unknown(x[1]))return false;
    const U z=textAt(x[1]);if(!z)return false;
    if(*(const U*)z!=size)continue;
    charge(size);
    if(!sameBytes(z,key,size))continue;
    if(some)return false; // refuses a repeat
    some=true;at=k;}}
  if(!some){out=makeRec(1);return !failed;}
  out=makeRec(2);if(failed)return false;
  ((U*)out)[1]=1;((U*)out)[2]=j==indexFn?at:((const U*)h[0])[at];return true;}
 // Whether the texts at x and y are the same for n bytes.
 D bool sameBytes(U x,U y,U n)const{
  const U*p=(const U*)x+1,*q=(const U*)y+1;
  for(;n>=8;n-=8)if(*p++!=*q++)return false;
  return !n||!((*p^*q)<<(64-8*n));}
 // Puts a copy in the place of v, as the function that copies type j does. False for a generic one.
 D __noinline__ bool copied(int j,U&v){
  const Decl&d=g.d[j];
  if(shared(v)){if(d.space==StdSpace&&g.eq(d.name,"Vec"))v=listOf(v);return true;}
  if(d.generics)return false;
  v=copyOf(Named+j,v);return true;}
 // Runs the instructions of derive_fast.cuh for as long as they do, with all that changes in registers. What they
 // do not know or what would fail is left to runSlice, which then sees the same state and counts the same work.
 D __noinline__ void quick(int sliceLimit,int&nextFp){
  const int start=fastOf[frames[depth-1].fn];frames[depth-1].code=start+1;
  if(start<0)return; // a constant, for one: see keep()
  const Fast*code=fast+start;U*const st=stack,*const locs=locals;U*loc=locs+frames[depth-1].fp;
  const U low=U(heap),still=((const U*)heap)[1],home=this->home;
  int left=min(sliceLimit-work,maxSteps-steps);
  auto spend=[&]{left=min(left,sliceLimit-work);}; // after work beside the steps
  int s=sp,did=0;unsigned ip=unsigned(frames[depth-1].ip);
#ifdef DERIVE_TRACE
  int seen=0;
#define DERIVE_SEEN if(trace){trace[frames[depth-1].fn*3]+=unsigned(did-seen);seen=did;}
#else
#define DERIVE_SEEN
#endif
  // Each of these is one condition: branches are most of what a step costs. low can always be read.
  auto in=[&](U v,U n)->bool{U at=v-low;return !(v&7)&(at<VmHeapBytes)&(n<=(VmHeapBytes-at)/8);};
  auto rec=[&](U v)->bool{bool is=in(v,1);U n=*(const U*)(is?v:low);return is&(n<DeriveHeapPerTask/8)&in(v,n+1);};
  auto list=[&](U v)->bool{bool is=in(v,3);const U*h=(const U*)(is?v:low);return is&(h[1]<=h[2])&(!h[2]|in(h[0],h[2]));};
  // Reads field k-1 of the record at v.
  auto part=[&](U&v,unsigned k)->bool{
   const U at=v-low;const bool is=!(v&7)&(at<VmHeapBytes-2048);
   const U*p=(const U*)(is?v:low);const U n=p[0],x=p[k];
   const bool good=is&(k<=n)&(n<(VmHeapBytes-at)/8);
   v=good?x:v;return good;};
  while(did<left){
   const Fast u=code[ip];
#ifdef DERIVE_TRACE
   tick(u.mid+(u.mid<MidOut?(u.to==ToBranch?32:u.to>ToBranch?64:0)+(u.field1?128:0):0));
#endif
   if(u.mid<MidOut){
    if((s<u.need)|(s>1020))goto out;
    int top=s-u.pop;
    const U*p=u.from==FromLocal?loc+u.a:u.from==FromVal?&code[ip].val:st+(s>0?s-1:0);
    U v=*p;
    v=u.from==FromError?errReg:u.from==FromAddress?home+U(loc-locs+u.a)*8:v;
    if(u.field1){if(!part(v,u.field1))goto out;if(u.field2&&!part(v,u.field2))goto out;}
    if(u.mid){
     U l=v,r=v;
     if(u.mid<MidLen){
      if(u.second){r=*(u.second==FromLocal?loc+u.b:&code[ip].val);if(u.field3&&!part(r,u.field3))goto out;}
      else l=st[top];
      if(u.mid!=MidPair&&(unknown(l)|unknown(r)))goto out;}
     switch(u.mid){
     case MidPair:st[top++]=l;v=r;break;
     case MidCompare:{
      const U flip=U(u.flip&2)<<62;l^=flip;r^=flip;
      v=(u.sub&(l<r?FastLess:l==r?FastSame:FastMore))!=0;break;}
     case MidAdd:v=l+r;if(v<l)goto out;break;
     case MidSub:if(l<r)goto out;v=l-r;break;
     case MidAnd:v=l&r;break;
     case MidOr:v=l|r;break;
     case MidXor:v=l^r;break;
     case MidGet:{if(!list(l))goto out;const U*h=(const U*)l;if(r>=h[1])goto out;v=((const U*)h[0])[r];break;}
     case MidSameText:{
      const U x=textAt(l),y=textAt(r);if(!x||!y)goto out;
      const U n=*(const U*)x;bool same=n==*(const U*)y;
      if(same){charge(n/8);same=sameBytes(x,y,n);spend();}
      v=same!=bool(u.flip&1);break;}
     case MidLen:if(!list(v))goto out;v=((const U*)v)[1];break;
     case MidByte:{const U x=textAt(l);if(!x||r>=*(const U*)x)goto out;v=((const unsigned char*)x)[8+r];break;}
     case MidLength:if(!textAt(v))goto out;v=*(const U*)v;break;
     case MidNot:if(unknown(v))goto out;v=!v;break;
     case MidRef:{const U at=v-home;if(!(v&7)&(at<VmLocals*8))v=locs[at/8];else{if(!in(v,1))goto out;v=*(const U*)v;}break;}
     case MidPlace:if(!unknown(v))v+=U(u.field3)*8;break;
     default:goto out;}}
    if(u.to>=ToBranch){
     if(u.to==ToBranch){if(unknown(v))goto out;s=top;did+=u.count;ip=unsigned(v?u.next:u.target);continue;}
     const VmFrame*const now=frames+depth-1,*const old=now-(depth>1);
     const int back=old->code-1,base=now->retSp;
     if((depth<=1)|(back<0)|(base>=1024))goto out;
     did+=u.count;
     DERIVE_SEEN
     errReg=u.to==ToReturnOk?0:errReg;
     if(((const FastHead*)(code-1))->region>RegionClean){v=release(*now,v);spend();}
     nextFp=now->top;depth--;
     st[base]=v;s=base+1;
     code=fast+back;loc=locs+old->fp;ip=unsigned(old->ip);continue;}
    *(u.to==ToLocal?loc+u.c:st+top)=v;
    s=top+(u.to==ToStack);did+=u.count;ip=unsigned(u.next);continue;}
   switch(u.mid){
   case MidInvoke:{
    const int to=u.target,argc=int(unsigned(u.val)),at=int(u.val>>32);
    // The last argument may come with it. Until the call is sure, s stays as it was.
    int top=s;if(s>1020)goto out;
    if(u.from==FromLocal){U v=loc[u.a];if(u.field1&&!part(v,u.field1))goto out;if(u.field2&&!part(v,u.field2))goto out;st[top++]=v;}
    if((to==lenFn)|(to==viewFn)|(to==indexFn)|(met!=7)){
     if(met!=7){const Decl&d=g.d[to];if(d.space==StdSpace||d.space==StdMetaSpace)meet(to);}
     if(to==lenFn||to==viewFn||to==indexFn){
      const int n=to==lenFn?1:2;U v;
      if(argc==n&&top>=n&&native(to,st+top-n,v)){if(to==indexFn)errReg=0;s=top-n;st[s++]=v;spend();did+=u.count;ip+=u.count;continue;}
      if(failed)goto out;}}
    const Fast*const body=fast+(at<0?1:at);const int nl=((const FastHead*)(body-1))->nl;
    if((at>=0)&(nl==FastCopier)&(argc==1)&(top>0)&(depth<DeriveMaxCallDepth)){
     if(!unknown(st[top-1])&&!copied(to,st[top-1]))goto out;
     s=top;did+=u.count;ip+=u.count;spend();if(failed)goto out;
     continue;}
    if((at<0)|(depth>=DeriveMaxCallDepth)|(nextFp+nl>VmLocals-4)|(argc<0)|(argc>nl)|(top<argc))goto out;
    did+=u.count;DERIVE_SEEN
    s=top-argc;
    U*const into=locs+nextFp;
    // Without branches for the first four.
    for(int k=0;k<4;k++){const U x=st[s+k];into[k]=k<argc?x:0;}
    if(nl>4)for(int k=4;k<nl;k++)into[k]=k<argc?st[s+k]:0;
    work+=nl/WorkWords;spend();
    VmFrame*const now=frames+depth++;
    now[-1].ip=int(ip)+u.count;
    now->fn=to;now->ip=0;now->fp=nextFp;now->retSp=s;now->top=nextFp;now->localSub=false;now->heap=int(heapUsed);now->code=at+1;
    nextFp+=nl;code=body;loc=into;ip=0;continue;}
   case MidStoreRef:{
    if(s<=1)goto out;
    const U v=st[s-2],at=v-home;
    if(!(v&7)&(at<VmLocals*8))locs[at/8]=st[s-1];
    else{if(!in(v,1)||v-low<still)goto out;*(U*)v=st[s-1];}
    s-=2;break;}
   case MidPack:{
    const int n=u.target;if(n<0||s<n||s-n>=1024)goto out;
    const size_t bytes=size_t(n+1)*8;if(bytes>heapCap-heapUsed)goto out;
    U*p=(U*)(heap+heapUsed);heapUsed+=bytes;charge(U(n+1));spend();
    p[0]=U(n);s-=n;for(int k=0;k<n;k++)p[1+k]=st[s+k];
    st[s++]=U(p);break;}
   case MidCopy:{
    if(s<=0||unknown(st[s-1])||!rec(st[s-1]))goto out;
    const U*from=(const U*)st[s-1];const U n=from[0];const size_t bytes=size_t(n+1)*8;
    if(bytes>heapCap-heapUsed)goto out;
    U*to=(U*)(heap+heapUsed);heapUsed+=bytes;charge(n+1);charge(n);spend();
    for(U k=0;k<=n;k++)to[k]=from[k];
    st[s-1]=U(to);break;}
   case MidText: // these use sp
    sp=s;frames[depth-1].ip=int(ip)+1;text(u.target);
    s=sp;spend();
    if(failed){did++;ip++;goto out;}
    break;
   default:goto out;}
   did++;ip++;}
 out:
  frames[depth-1].ip=int(ip);sp=s;
  work+=did;steps+=did;
  DERIVE_SEEN
 }
 // Runs until sliceLimit work is done; returns true when finished (result in outVal) or failed, false if yielded.
 D bool runSlice(int&nextFp,int sliceLimit,U&outVal){
  while(depth>0&&!failed){
   quick(sliceLimit,nextFp);
   if(failed)return true;
   if(work>=sliceLimit)return false;
   work++;
   if(++steps>maxSteps){trapMsg(8,"exceeded step limit",U(maxSteps));diag->own=maxSteps<DeriveMaxSteps;return true;}
   VmFrame&fr=frames[depth-1];
   const Function&f=g.f[fr.fn];
   if(fr.ip<0||fr.ip>=f.no){trap(8);return true;}
   Op u=f.ir[fr.ip++];
   int a=u.a;
#ifdef DERIVE_TRACE
   tick(256+(u.op&1023));
   struct Count{DeriveVm&vm;int fn,op,was;D ~Count(){
    if(!vm.trace)return;
    vm.trace[fn*3+1]++;vm.trace[fn*3+2]+=unsigned(vm.work-was);vm.trace[vm.g.r->nf*3+(op&1023)]++;}}count{*this,fr.fn,u.op,work};
#endif
   // A type's own slot holds the function that copies it, see lower_clone.cuh.
   bool copier=g.d[fr.fn].tag==Struct||g.d[fr.fn].tag==Enum;
   switch(u.op){
   case Push:push(u.val);break;
   case PushError:push(errReg);break;
   case Load:push(locals[fr.fp+a]);break;
   case Store:locals[fr.fp+a]=take();break;
   case Drop:take();break;
   case Dup:{U v=sp>0?stack[sp-1]:0;push(v);break;}
   case Jump:fr.ip=a;break;
   case Zero:if(!pop())fr.ip=a;break;
   case CallLocal:{
    if(depth>=DeriveMaxCallDepth){trapMsg(8,"exceeded call depth limit",DeriveMaxCallDepth);return true;}
    frames[depth++]={fr.fn,a,fr.fp,sp,nextFp,true,INT_MAX};break;}
   case RetLocal:{
    if(!fr.localSub){trap(8);return true;}
    depth--;break;}
   case LeaveClosure:
    if(u.val!=1){if(u.val)errReg=0;U rv=take();nextFp=fr.top;sp=fr.retSp;depth--;push(rv);break;}
    errReg=take();nextFp=fr.top;sp=fr.retSp;depth--;push(0);break;
   case EnterClosure:trap(5);return true; // CallSlot does its work
   case CodeAddr:push(ClosureCode|U(fr.fn)<<24|U(a));break;
   case FramePtr:push(home+U(fr.fp)*8);break;
   case Ret:case RetOk:{
    U rv=take();
    if(u.op==RetOk)errReg=0;
    int rSp=fr.retSp;
    nextFp=fr.top;
    depth--;sp=rSp;
    if(depth==0){outVal=rv;return true;}
    push(release(fr,rv));break;}
   case RetError:{
    errReg=take();
    int rSp=fr.retSp;
    nextFp=fr.top;
    depth--;sp=rSp;
    if(depth==0){
     // See lower_fail.cuh: [declaration of its type, value, type name]. A deriver may refuse this way too.
     const U*e=record(errReg);int j=e&&!unknown(errReg)&&e[0]>1&&e[1]<U(g.r->nf)?int(e[1]):-1;
     if(j>=0&&g.d[j].tag==Struct&&g.d[j].space==StdMetaSpace&&g.eq(g.d[j].name,"Refused")){
      int at=findField(g.d[j],"field"),why=findField(g.d[j],"reason");const U*v=record(e[2]);
      if(at>=0&&why>=0&&v&&!unknown(e[2])&&v[0]==U(g.d[j].count)&&!unknown(v[1+at])&&!unknown(v[1+why])){trapRefuse(textAt(v[1+at]),textAt(v[1+why]));return true;}}
     trapMsg(5,"failed with uncaught error");return true;}
    push(0);break;}
   case CallSlot:case Invoke:{
    int dest=a,argc=int(u.val);
    if(u.op==CallSlot){
     // A table stays on top as the last argument. Any other record there is a closure.
     const U*h=record(sp>0?stack[sp-1]:0);argc=a;
     if(!h||unknown(U(h))||u.val>=h[0]){trap(8);return true;}
     U code=h[1+u.val];
     if(code>>48==ClosureCode>>48){
      // See enterClosure in x86.cuh. One that captures runs in the frame it was made in.
      const int fn=int(code>>24&0xffffff),entry=int(code&0xffffff);const Function&cf=g.f[fn];
      if(entry>=cf.no||cf.ir[entry].op!=EnterClosure){trap(5);return true;}
      const U shape=cf.ir[entry].val;const int first=int(unsigned(shape)),n=int(shape>>32&0x3fffffff);const bool own=shape>>63;
      if(shape&PacketFrame||n>argc-1||(!own&&h[0]<2)){trapMsg(5,"called a closure of a kind that is not supported");return true;}
      if(depth>=DeriveMaxCallDepth){trapMsg(8,"exceeded call depth limit",DeriveMaxCallDepth);return true;}
      int cfp=nextFp,top=nextFp;
      if(own){
       if(nextFp+cf.nl>VmLocals){trapMsg(8,"exceeded local frame limit",VmLocals);return true;}
       charge(U(cf.nl));for(int k=0;k<cf.nl;k++)locals[nextFp+k]=0;
       nextFp+=cf.nl;}
      else{
       U at=h[2]-home;
       if(at&7||at/8+U(cf.nl)>VmLocals){trap(8);return true;}
       cfp=int(at/8);}
      // The record is the last argument. Of more than it reads, the closure takes those next to the record.
      take();for(int k=n;k-->0;)locals[cfp+first+k]=take();
      for(int k=n;k<argc-1;k++)take();
      frames[depth++]={fn,entry+1,cfp,sp,top,false,INT_MAX};break;}
     if(code>>32!=ItemCode>>32){trap(8);return true;}
     dest=int(code&0xffffffff);}
    if(depth>=DeriveMaxCallDepth){trapMsg(8,"exceeded call depth limit",DeriveMaxCallDepth);return true;}
    if(g.d[dest].tag==Struct||g.d[dest].tag==Enum){
     if(argc==1&&sp>0&&unknown(stack[sp-1]))break;
     if(argc>0&&sp>=argc&&shared(stack[sp-argc])){
      sp-=argc-1; // what follows says how to copy the parts
      // Most lists are cloned to add to them, as std.meta.builder does with the types. Their items stay shared.
      if(g.d[dest].space==StdSpace&&g.eq(g.d[dest].name,"Vec"))stack[sp-1]=listOf(stack[sp-1]);
      if(failed)return true;
      break;}
     if(argc==1&&sp>0&&copied(dest,stack[sp-1])){if(failed)return true;break;}}
    const Function&cf=g.f[dest];
    if(cf.no<=0){trap(5);return true;}
    if(nextFp+cf.nl>VmLocals){trapMsg(8,"exceeded local frame limit",VmLocals);return true;}
    charge(U(cf.nl));for(int k=0;k<cf.nl;k++)locals[nextFp+k]=0;
    for(int k=argc-1;k>=0;k--)locals[nextFp+k]=take();
    int cfp=nextFp;nextFp+=cf.nl;
    frames[depth++]={dest,0,cfp,sp,cfp,false,int(heapUsed)};break;}
   case Pack:{
    U rec=makeRec(a);if(failed)return true;
    U*p=(U*)rec;
    for(int k=a;k>=1;k--)p[k]=take();
    push(rec);break;}
   case Copy:{
    U*src=record(take());if(unknown(U(src))){push(U(src));break;}if(!src){trap(8);return true;}
    U n=src[0];
    U*dst=(U*)alloc(size_t(n+1)*8);if(!dst)return true;
    charge(n);for(U k=0;k<=n;k++)dst[k]=src[k];
    push((U)dst);break;}
   case Field:{U*p=record(take());if(unknown(U(p))){push(U(p));break;}if(!p||U(a)>=p[0]){trap(8);return true;}push(p[a+1]);break;}
   case SetField:{U v=take();U*p=record(pop());if(!p||U(a)>=p[0]){trap(8);return true;}if(!writes(p))return true;p[a+1]=v;break;}
   case Length:{const U p=textAt(pop());if(!p){trap(8);return true;}push(*(const U*)p);break;}
   case LocalAddr:push(home+U(fr.fp+a)*8);break;
   case FieldAddr:{U p=take();push(unknown(p)?p:p+U(a+1)*8);break;}
   case ViewAddr:{U idx=pop();U*hdr=header(pop());if(!hdr||idx>=hdr[1]){trap(8);return true;}push(hdr[0]+idx*8);break;}
   case IndexAddr:{U idx=pop();U*rec=record(pop());if(!rec||idx>=rec[0]){trap(8);return true;}push((U)(rec+1+idx));break;}
   case ViewArray:{U*rec=record(pop());if(!rec){trap(8);return true;}U*hdr=(U*)alloc(24);if(!hdr)return true;hdr[0]=(U)(rec+1);hdr[1]=rec[0];hdr[2]=rec[0];push((U)hdr);break;}
   case Index:{U idx=pop();U*rec=record(pop());if(!rec||idx>=rec[0]){trap(8);return true;}push(rec[1+idx]);break;}
   case SetIndex:{U v=take(),idx=pop();U*rec=record(pop());if(!rec||idx>=rec[0]){trap(8);return true;}if(!writes(rec))return true;rec[1+idx]=v;break;}
   case LoadInd:{U*p=ref(take());if(unknown(U(p))){push(U(p));break;}if(!p){trap(8);return true;}push(*p);break;}
   case StoreInd:{U v=take();U*p=ref(take());if(unknown(U(p)))break;if(!p){trap(8);return true;}if(!writes(p))return true;*p=v;if(g.d[fr.fn].tag==Const)keep();break;}
   case Narrow:push(fit(a?a:Byte,pop()));break;
   case Convert:
    if(floating(a)||floating(int(u.val))){trap(5);return true;}
    push(fit(int(u.val),pop()));break;
   case Not:push(!pop());break;
   case Neg:push(arith('-',a,0,pop()));if(failed)return true;break;
   case '~':push(fit(a,~pop()));break;
   case Bytes:{
    if(u.val&(ByteData|CstrData)){trap(5);return true;}
    const int at=fastOf[fr.fn];
    push(at<0?literalText(a,u.val):fast[at+fr.ip-1].val);if(failed)return true;break;}
   case RtOp:{
    text(a);if(failed)return true;break;}
   case Fill:{
    U v=take(),r=makeRec(a);if(failed)return true;
    charge(U(a));for(int k=1;k<=a;k++)((U*)r)[k]=v;
    push(r);break;}
   case Num::Intrinsic:{U v=intrinsic(a,int(u.val));if(failed)return true;push(v);break;}
   case Show:{
    if(floating(a)){trap(5);return true;}
    U v=pop();
    char text[20];int at=20;
    bool minus=isSigned(a)&&v>>63;
    if(minus)v=0-v;
    do{text[--at]=char('0'+v%10);v/=10;}while(v);
    char*p=(char*)alloc(8+size_t(20-at+minus));if(!p)return true;
    *(U*)p=U(20-at+minus);
    if(minus)p[8]='-';
    for(int k=at;k<20;k++)p[8+minus+k-at]=text[k];
    push((U)p);break;}
   case Constant:push(makeStr((const char*)&u.val,a));break; // a short text, see Lower::fixed
   case Cat:{
    U b=textAt(pop()),l=textAt(pop());
    if(!l||!b){trap(8);return true;}
    U ll=*(U*)l,bl=*(U*)b;
    char*p=(char*)alloc(8+size_t(ll+bl));if(!p)return true;
    *(U*)p=ll+bl;
    copyBytes(p+8,(const char*)l+8,ll);copyBytes(p+8+ll,(const char*)b+8,bl);
    push((U)p);break;}
   case Check:{if(!pop()&&a!=QuoteCheck){trap(5);return true;}break;}
   case HeapMark:case HeapReset:case HeapNop:break;
   case BufOp:{
    switch(a){
    case BufNew:push(makeBuf(0));break;
    case BufFilled:{U val=take(),cnt=pop();U b=makeBuf(cnt);if(failed)return true;
     U*hdr=(U*)b;U*dat=(U*)hdr[0];charge(cnt);for(U k=0;k<cnt;k++)dat[k]=val;hdr[1]=cnt;push(b);break;}
    case BufLen:{
     if(sp>0&&unknown(stack[sp-1])&&(copier||(fr.ip>1&&f.ir[fr.ip-2].op==Dup&&f.ir[fr.ip].op==Load&&f.ir[fr.ip+1].op=='>'))){stack[sp-1]=0;break;}
     U*hdr=header(pop());if(!hdr){trap(8);return true;}push(hdr[1]);break;}
    case BufGet:{U idx=pop();U*hdr=header(pop());if(!hdr||idx>=hdr[1]){trap(8);return true;}push(((U*)hdr[0])[idx]);break;}
    case BufSet:{U val=take(),idx=pop();U*hdr=header(pop());if(!hdr||idx>=hdr[1]){trap(8);return true;}if(!writes((const U*)hdr[0]))return true;((U*)hdr[0])[idx]=val;push(0);break;}
    case BufPush:{U val=take(),h=pop();bufPush(h,val);push(0);break;}
    case BufPop:{U*hdr=header(pop());if(!hdr||hdr[1]==0){trap(8);return true;}if(!writes(hdr))return true;hdr[1]--;push(((U*)hdr[0])[hdr[1]]);break;}
    case BufGrow:case BufGrowU8:{
     U cap=pop(),used=pop();U*hdr=header(pop());
     if(!hdr||used>hdr[1]||used>cap){trap(8);return true;}
     if(!writes(hdr)||!writes((const U*)hdr[0]))return true;
     if(cap>hdr[2]){
      U n=hdr[2]*2>cap?hdr[2]*2:cap;
      if(n>DeriveHeapPerTask/8){trapMsg(8,"exceeded heap limit",DeriveHeapPerTask);return true;}
      U*nd=(U*)alloc(size_t(n)*8);if(!nd)return true;
      charge(used);for(U k=0;k<used;k++)nd[k]=((U*)hdr[0])[k];
      hdr[0]=(U)nd;hdr[2]=n;}
     if(a==BufGrowU8)hdr[1]=cap;
     push(0);break;}
    case BufTruncate:{U n=pop();U*hdr=header(pop());if(!hdr){trap(8);return true;}if(!writes(hdr))return true;if(n<hdr[1])hdr[1]=n;push(0);break;}
    case BufDropFrom:{U from=pop();U*hdr=header(pop());if(!hdr||from>hdr[1]){trap(8);return true;}if(!shared(U(hdr)))hdr[0]=hdr[1]=hdr[2]=0;push(0);break;} // it was moved here
    case BufSwap:{U y=pop(),x=pop();U*hdr=header(pop());if(!hdr||x>=hdr[1]||y>=hdr[1]){trap(8);return true;}
     if(!writes((const U*)hdr[0]))return true;
     U*dat=(U*)hdr[0],v=dat[x];dat[x]=dat[y];dat[y]=v;push(0);break;}
    case BufSlice:{U hi=pop(),lo=pop();U*hdr=header(pop());if(!hdr||hi>hdr[1]||lo>hi){trap(8);return true;}
     U*nh=(U*)alloc(24);if(!nh)return true;
     nh[0]=hdr[0]+lo*8;nh[1]=nh[2]=hi-lo;push((U)nh);break;}
    case BufIntoStr:{U n=pop();U*hdr=header(pop());if(!hdr||n>hdr[1]){trap(8);return true;}
     char*p=(char*)alloc(8+size_t(n));if(!p)return true;
     *(U*)p=n;charge(n);for(U k=0;k<n;k++)p[8+k]=char(((U*)hdr[0])[k]);
     push((U)p);break;}
    case BufCopyWithin:case BufCopySlice:case BufCopyStr:{
     U n=pop(),from=pop(),src=a==BufCopyWithin?0:pop(),to=pop();U*hdr=header(pop());
     if(a==BufCopyWithin)src=(U)hdr;
     if(!hdr||!(src=a==BufCopyStr?textAt(src):U(header(src)))){trap(8);return true;}
     U len=a==BufCopyStr?*(const U*)src:((const U*)src)[1];
     if(from>len||n>len-from||to>hdr[2]||n>hdr[2]-to){trap(8);return true;}
     U*dst=(U*)hdr[0]+to;charge(n);
     if(!writes(hdr)||!writes(dst))return true;
     if(a==BufCopyStr)for(U k=0;k<n;k++)dst[k]=((const unsigned char*)src)[8+from+k];
     else{
      const U*q=*(const U*const*)src+from;
      if(dst>q)for(U k=n;k-->0;)dst[k]=q[k];
      else for(U k=0;k<n;k++)dst[k]=q[k];}
     if(to+n>hdr[1])hdr[1]=to+n;
     push(0);break;}
    case BufClone:{U*hdr=header(take());if(unknown(U(hdr))){push(U(hdr));break;}if(!hdr){trap(8);return true;}
     U nb=makeBuf(hdr[1]);if(failed)return true;
     U*nh=(U*)nb;nh[1]=hdr[1];U*od=(U*)hdr[0],*nd=(U*)nh[0];
     charge(hdr[1]);for(U k=0;k<hdr[1];k++)nd[k]=od[k];push(nb);break;}
    default:trap(5);return true;}
    break;}
   case '+':case '-':case '*':case '/':case '%':
   case Eq:case Ne:case '<':case '>':case Le:case Ge:
   case '&':case '|':case '^':case Num::Shl:case Num::Shr:{
    if(copier&&u.op==Eq&&sp>1&&unknown(stack[sp-2])){sp-=2;push(0);break;} // no variant's parts to copy
    U r=pop(),l=pop(),res=0;
    bool sgn=isSigned(a);
    if(floating(a)){trap(5);return true;}
    if(u.op==Eq)res=(l==r);
    else if(u.op==Ne)res=(l!=r);
    else if(u.op=='<')res=sgn?((long long)l<(long long)r):(l<r);
    else if(u.op=='>')res=sgn?((long long)l>(long long)r):(l>r);
    else if(u.op==Le)res=sgn?((long long)l<=(long long)r):(l<=r);
    else if(u.op==Ge)res=sgn?((long long)l>=(long long)r):(l>=r);
    else if(u.op=='&')res=l&r;
    else if(u.op=='|')res=l|r;
    else if(u.op=='^')res=l^r;
    else{res=arith(u.op,a,l,r);if(failed)return true;}
    push(res);break;}
   // [count, item of each operation], as a table of code has it. CallSlot finds the item there.
   case ImplTable:{
    U rec=makeRec(int(u.val));if(failed)return true;
    for(int k=0;k<int(u.val);k++){int op=a+1;while(g.d[op].slot!=k)op++;((U*)rec)[1+k]=ItemCode|U(op);}
    push(rec);break;}
   case Address:push(ItemCode|U(a));break;
   case MemOp:{
    if(a==MemFree||a==MemKeep||a==MemSettle||a==MemFence){take();push(0);break;} // all about the heap of compiled code
    if(a==MemStrFromParts){ // a string to push to, see str_with_capacity in lower_target.cuh. Room is not kept.
     pop();const U len=pop();pop();if(failed)return true;
     if(len){trap(5);return true;}
     push(makeStr("",0));break;}
    if(a==MemLoadU32Le||a==MemLoadU64Le){
     U at=pop(),z=textAt(pop()),w=a==MemLoadU32Le?4:8,v=0;
     if(!z||*(const U*)z<w||at>*(const U*)z-w){trap(8);return true;}
     for(U k=0;k<w;k++)v|=U(((const unsigned char*)z)[8+at+k])<<8*k;
     push(v);break;}
    trap(5);return true;}
   case SimdOp:vectors(a,u.val);if(failed)return true;break;
   case Slot:{
    if(!memo&&!(memo=makeBuf(4)))return true;
    const U*h=(const U*)memo,*q=(const U*)h[0];U at=0;
    charge(h[1]);for(U k=0;k<h[1]&&!at;k+=2)if(q[k]==U(a))at=q[k+1];
    if(!at){at=(U)alloc(8);if(!at)return true;bufPush(memo,U(a));bufPush(memo,at);keep();}
    push(at);break;}
   case ByteOp:{
    U v=a==ByteWrite?pop():0,at=a==ByteZero?0:pop(),from=pop();
    if(a==ByteWrite){U*p=ref(from);from=p?*p:0;}
    U*hdr=header(from);int w=int(u.val);
    if(!hdr){trap(8);return true;}
    U*q=(U*)hdr[0];
    if((a==ByteZero||a==ByteWrite)&&!writes(q))return true;
    if(a==ByteZero){charge(hdr[1]);for(U k=0;k<hdr[1];k++)q[k]=0;push(0);break;}
    if(at>hdr[1]||U(w)>hdr[1]-at){trap(8);return true;}
    if(a==ByteWrite){for(int k=0;k<w;k++)q[at+k]=v>>8*k&255;push(0);}
    else{for(int k=w;k-->0;)v=v<<8|q[at+k];push(v);}
    break;}
   default:trapMsg(5,"ran an operation that is not supported",U(u.op));return true;}}
  return true;}
};

// Reads @budget(max_steps: N) before fnDecl if present; always capped by DeriveMaxSteps.
D int deriveBudget(Job&g,int fnDecl){
 // Source::heads knows only the items of the request.
 int p=g.d[fnDecl].name;while(p>1&&g.k(p-1)=='.')p-=2;
 while(p>1&&(g.eq(p-1,W("fn"))||g.eq(p-1,W("pub"))||g.eq(p-1,W("priv"))))p--;
 int start=attributesFrom(g,p);
 for(int q=start;q+3<p;q++){
  if(g.k(q)=='@'&&g.eq(q+1,"budget")&&g.k(q+2)=='('){
   int close=g.t[q+2].mate;
   for(int k=q+3;k+2<close;k++){
    if(g.eq(k,"max_steps")&&g.k(k+1)==':'&&g.k(k+2)=='0'){
     U v=0;Token tk=g.t[k+2];
     for(int z=0;z<tk.len;z++){
      char c=g.s[tk.pos+z];if(c=='_')continue;if(c<'0'||c>'9')break;
      v=v*10+U(c-'0');if(v>U(DeriveMaxSteps))return DeriveMaxSteps;}
     return v?int(v):1;}}}}
 return DeriveMaxSteps;}

#include "plan_text.cuh"

// Reads the body that was just written as function i. False with an error when the parser does not take it.
D __noinline__ bool parsePlan(DeriveVm&vm,int i,int start,int end,U top){
 // With a report behind it the first error stays. Those that follow from it can stand before it.
 Report none,own;none.error=0;none.pos=0x7fffffff;none.shared=nullptr;
 U at1=0;own=none;own.shared=&none;own.own=&at1;own.special=0;own.features=0;own.quiet=false;own.nt=end;own.nf=vm.g.r->nf;own.entry=-1;
 Job q=vm.g;q.r=&own;
 Function f=q.f[i];f.nn=0;f.tree[0]={};
 Parser c{{q,start,&q.d[i]},&f,0};
 c.top=top;c.writers=vm.g.r->writers;c.enter(i);if(q.d[i].owner>=0)c.self=q.d[q.d[i].owner].types[0];
 int root=c.block();
 if(!own.error&&c.p!=end)c.fail(3,c.p);
 if(!own.error){
  Decl&d=vm.g.d[i];
  d.region=regionOf(vm.g,d);
  if(d.ret>=Named&&(d.views>>ViewNamed||holds(vm.g,d.ret,true)))d.views|=1ull<<ViewHeld;
  vm.g.f[i].nn=f.nn;vm.g.f[i].root=root;return true;}
 own.pos=int(at1>>32);
#ifdef DERIVE_TRACE
 {int near=start,deep=0,most=0,ifs=0,loops=0;
 for(int z=start;z<end;z++){
  if(q.t[z].pos<=own.pos)near=z;
  if(q.k(z)=='{'||q.k(z)=='(')most=max(most,++deep);else if(q.k(z)=='}'||q.k(z)==')')deep--;
  ifs+=q.word(z)==W("if");loops+=q.word(z)==W("loop");}
 printf("trace plan error %d token %d of %d, deepest %d, %d if, %d loop, stack left %d\n",own.error,near-start,end-start,most,ifs,loops,int(stackAt()-top));
 for(int z=start;z<near+40&&z<end;z++)if(z<start+700||z>near-300){const Token&t=q.t[z];char w[65];int n=min(t.len,64);for(int k=0;k<n;k++)w[k]=q.s[t.pos+k];w[n]=0;printf(q.line(z)?"\n%s":" %s",w);}
 printf("\ntrace plan end\n");}
#endif
 char why[160];int at=0;
 if(own.error==10)msgPutStr(why,at,64,"wrote code with an unknown name, near ");
 else if(own.error==8)msgPutStr(why,at,64,"wrote code that is too large or nested too deep, near ");
 else msgPutStr(why,at,64,"wrote code that does not parse, near ");
 const char*s=vm.g.s;int from=max(own.pos-30,vm.g.t[start].pos),to=min(own.pos+30,vm.g.t[end-1].pos+1);
 for(int k=from;k<to&&at<150;k++){char z=s[k];why[at++]=z=='\n'||(unsigned char)z>126?' ':z;}
 why[at]=0;
 vm.trapMsg(own.error==8?8:5,why);return false;}

// Executes each @deriver(f) on GPU (1 thread per DeriveTask) in slices of bounded work.
// emitMode==0: run VM slice; on finish, count exact nodes/strings/tokens per op into opPlans[].
// emitMode==1: bind exact-sized Function arenas from opArena+opPlans[], write the code via PlanWriter and parse it.
// slice[0] says that a task has not ended, slice[1] gets the most work that one did. With no work left to
// give, sliceWork is 0: every task that has not ended fails, also one that never ran.
// Gives each function that derivers may run its place among the instructions of derive_fast.cuh, or -1.
// An instruction more than the code has stops at its end, and one before the first is the FastHead.
KERNEL void placeFast(Job g,int n,int*of,int*total){
 INDEX;if(i>=n)return;
 const Decl&d=g.d[i];const Function&f=g.f[i];
 of[i]=-1;
 if((i<g.base||d.flags&DeriveHelper)&&f.no>0&&f.no<=65000&&d.tag!=Const){
  size_t text=0;for(int k=0;k<f.no;k++)if(plainText(f.ir[k]))text+=textRoom(f.ir[k]);
  of[i]=atomicAdd(total,(f.no+2+int((text+sizeof(Fast)-1)/sizeof(Fast))+FastLine-1)/FastLine*FastLine)+1;}}
KERNEL void fillFast(Job g,int n,const int*of,Fast*fast){
 INDEX;if(i>=n||of[i]<0)return;
 const Function&f=g.f[i];Fast*to=fast+of[i];
 // Only functions are called; what copies a type runs under the type's own name.
 FastHead*h=(FastHead*)(to-1);h->nl=g.d[i].tag==Fn?f.nl:FastCopier;h->no=f.no;h->region=g.d[i].tag==Fn?g.d[i].region:0;
 // Texts never change, so those of literals are written once, behind the instructions, and are numbers to these.
 char*text=(char*)(to+f.no+1);
 for(int k=0;k<f.no;k++)if(plainText(f.ir[k])){decodeLiteral(g.s,f.ir[k].a,f.ir[k].val,text);to[k].val=U(text);text+=textRoom(f.ir[k]);}
 for(int k=0;k<=f.no;k++){
  Fast u=fastAt(f.ir,f.no,k,to);
  if(u.mid==MidInvoke)u.val=unsigned(u.val)|U(unsigned(u.target>=0&&u.target<n?of[u.target]:-1))<<32;
  to[k]=u;}}

KERNEL void runDerivers(Job g,const DeriveTask*tasks,int nTasks,int origNf,const Fast*fast,size_t fastBytes,const int*fastOf,char*vmPool,
 DeriveTaskErr*errs,DeriveVmState*states,int*slice,int sliceWork,DeriveOpPlan*opPlans,int roundOpStart,char*opArena,int emitMode){
 int tid=blockIdx.x*blockDim.x+threadIdx.x;
 if(tid>=nTasks)return;
 DeriveVmState&st=states[tid];
 DeriveTask tk=tasks[tid];
 int implIdx=origNf+tk.implSlot,trOps=g.d[tk.trait].ops,text;
 const int allOps=trOps+outputsOf(g,tk.trait,-1,text);
 DeriveOpPlan*plans=opPlans+(tk.opBase-roundOpStart);
 if(emitMode==0){
  if(st.phase>=2)return;
  if(st.phase==0){
   errs[tid].pos=0x7fffffff;errs[tid].code=errs[tid].own=0;if(!st.copies)errs[tid].work=0;errs[tid].msg[0]=0;
   for(int k=0;k<allOps;k++){plans[k]={};plans[k].opIdx=implIdx+1+k;}}
 }else{
  for(int k=0;k<allOps;k++){
   const DeriveOpPlan&pl=plans[k];
   char*p=opArena+pl.byteOff;
   Function&f=g.f[pl.opIdx];
   f={};f.nodes=pl.nodes;f.ops=pl.ops;f.names=pl.names;
   f.ir=(Op*)p;p+=size_t(pl.ops)*sizeof(Op);
   f.tree=(Node*)p;p+=size_t(pl.nodes)*sizeof(Node);
   f.locals=(Local*)p;p+=size_t(pl.names)*sizeof(Local);
   f.pc=(int*)p;p+=size_t(pl.ops+1)*sizeof(int);
   f.scope=(int*)p;
   if(st.phase==3){f.nn=f.root=1;f.tree[1]={Assert,tk.token,0,0,0,0,0};}}
  if(st.phase==3)return;}
 if(g.r->error){st.phase=3;return;}
 U top=stackAt();
 char*myPool=vmPool+size_t(tid)*DeriveHeapPerTask;
 __shared__ U liveWords[VmStack+VmLocals];__shared__ VmFrame liveFrames[DeriveMaxCallDepth];
 U*const stack=liveWords,*const locals=liveWords+VmStack,*const keptStack=(U*)myPool,*const keptLocals=keptStack+VmStack;
 VmFrame*const frames=liveFrames,*const keptFrames=(VmFrame*)(keptLocals+VmLocals);
 if(emitMode==0&&st.phase==1){
  for(int k=0;k<st.sp;k++)stack[k]=keptStack[k];
  for(int k=0;k<st.nextFp;k++)locals[k]=keptLocals[k];
  for(int k=0;k<st.depth;k++)frames[k]=keptFrames[k];}
 char*heap=myPool+VmHeapAt;
 size_t heapCap=VmHeapBytes;
 DeriveVm vm{g,tk.token,tk.trait,tk.target,&errs[tid],stack,locals,frames,heap,st.heapUsed,heapCap,
  st.sp,st.fp,st.depth,st.steps,st.phase==0?deriveBudget(g,tk.deriverFn):st.maxSteps,st.errReg,false};
 vm.defKeys=st.defKeys;vm.memo=st.memo;vm.fast=fast;vm.fastOf=fastOf;vm.fastBytes=fastBytes;vm.home=U(keptLocals);
 if(st.phase){vm.lenFn=st.native[0];vm.viewFn=st.native[1];vm.indexFn=st.native[2];vm.met=st.native[3];}
#ifdef DERIVE_TRACE
 if(emitMode==0){
  const size_t words=((size_t(g.r->nf)*3+1024)*4+7)&~size_t(7),bytes=words+DeriveVm::ClockKinds*16;
  vm.heapCap-=bytes;vm.trace=(unsigned*)(myPool+DeriveHeapPerTask-bytes);
  if(st.phase==0)for(size_t k=0;k<bytes/4;k++)vm.trace[k]=0;
  vm.clocks=(U*)((char*)vm.trace+words);vm.tick(255);}
#endif
 const Decl&dfn=g.d[tk.deriverFn];
 U plan=st.retVal;
 if(emitMode==0){
  int nextFp=st.nextFp;
  if(!sliceWork){vm.depth=0;vm.trapMsg(8,"exceeded the step limit of all derives together",DeriveLostWork);st.phase=3;return;}
  if(st.phase==0){
   if(dfn.count<1){vm.trap(4);st.phase=3;return;}
   if(!vm.alloc(16)){st.phase=3;return;} // see keep() and writes()
   U schema=vm.buildSchema(tk.target,tk.trait,dfn.types[0]);
   if(vm.failed){st.phase=3;return;}
   st.defKeys=vm.defKeys;
   if(!st.copies)((U*)heap)[1]=vm.heapUsed;
   vm.initRun(tk.deriverFn,schema,nextFp);
   if(vm.failed){st.phase=3;return;}
   st.phase=1;}
  bool done=vm.runSlice(nextFp,sliceWork,plan);
#ifdef DERIVE_TRACE
  vm.tick(255);
#endif
  atomicMax(slice+1,vm.work);errs[tid].work+=vm.work;
  if(vm.spoiled){st={};st.copies=1;*slice=1;return;}
  if(!done){
   for(int k=0;k<vm.sp;k++)keptStack[k]=stack[k];
   for(int k=0;k<nextFp;k++)keptLocals[k]=locals[k];
   for(int k=0;k<vm.depth;k++)keptFrames[k]=frames[k];
   st.heapUsed=vm.heapUsed;st.memo=vm.memo;st.sp=vm.sp;st.fp=vm.fp;st.depth=vm.depth;
   st.steps=vm.steps;st.maxSteps=vm.maxSteps;st.nextFp=nextFp;st.errReg=vm.errReg;
   st.native[0]=vm.lenFn;st.native[1]=vm.viewFn;st.native[2]=vm.indexFn;st.native[3]=vm.met;
   *slice=1;return;}
  st.retVal=plan;st.heapUsed=vm.heapUsed;
#ifdef DERIVE_TRACE
  printf("trace run with %s clones, heap %llu\n",st.copies?"real":"shared",(unsigned long long)vm.heapUsed);
  vm.showTrace();
#endif
  if(vm.failed){st.phase=3;return;}}
 int planDeclIdx=vm.unwrapNominal(dfn.ret);
 if(planDeclIdx<0||g.d[planDeclIdx].tag!=Enum||!plan){vm.trap(4);st.phase=3;return;}
 const Decl&pd=g.d[planDeclIdx];
 if(unknown(plan)){vm.trapUnknown(plan);st.phase=3;return;}
 const U*pr=vm.record(plan);
 if(!pr||!pr[0]){vm.trapMsg(5,"returned a malformed plan");st.phase=3;return;}
 int ptag=int(pr[1]);
 if(!PlanWriter::whole(pd,pr)){vm.trap(4);st.phase=3;return;}
 if(vm.g.eq(pd.fields[ptag],"Refuse")){
  int rw=pd.width(ptag);
  U fPtr=0,rPtr=0;
  for(int k=0;k<rw;k++){
   int lbl=pd.labels[pd.types[ptag]+k];
   if(lbl&&g.eq(lbl,"field"))fPtr=pr[2+k];
   else if(lbl&&g.eq(lbl,"reason"))rPtr=pr[2+k];}
  if(!fPtr&&!rPtr&&rw>=2){fPtr=pr[2];rPtr=pr[3];}
  else if(!rPtr&&rw==1)rPtr=pr[2];
  if(unknown(fPtr)||unknown(rPtr))vm.trapUnknown(unknown(fPtr)?fPtr:rPtr);
  else vm.trapRefuse(vm.textAt(fPtr),vm.textAt(rPtr));
  st.phase=3;return;}
 const bool many=vm.g.eq(pd.fields[ptag],"Items");
 if(!many&&!vm.g.eq(pd.fields[ptag],"Emit")){vm.trapMsg(5,"returned unsupported DerivePlan variant");st.phase=3;return;}
 // Extract pats, exprs, fns from DerivePlan.Emit payload by field label.
 int w=pd.width(ptag);
 U patsBuf=0,exprsBuf=0,fnsBuf=0,tysBuf=0,itemsBuf=0;int itemDeclIdx=-1;
 int patDeclIdx=-1,exprDeclIdx=-1,fnDeclIdx=-1,tyDeclIdx=-1;
 for(int k=0;k<w;k++){
  int lbl=pd.labels[pd.types[ptag]+k];
  int fty=pd.params[pd.types[ptag]+k];
  if(lbl&&g.eq(lbl,"pats")){patsBuf=vm.unwrapVec(fty,pr[2+k]);patDeclIdx=vm.vecElemNominal(fty);}
  else if(lbl&&g.eq(lbl,"exprs")){exprsBuf=vm.unwrapVec(fty,pr[2+k]);exprDeclIdx=vm.vecElemNominal(fty);}
  else if(lbl&&g.eq(lbl,"fns")){fnsBuf=vm.unwrapVec(fty,pr[2+k]);fnDeclIdx=vm.vecElemNominal(fty);}
  else if(lbl&&g.eq(lbl,"types")){tysBuf=vm.unwrapVec(fty,pr[2+k]);tyDeclIdx=vm.vecElemNominal(fty);}
  else if(lbl&&g.eq(lbl,"items")){itemsBuf=vm.unwrapVec(fty,pr[2+k]);itemDeclIdx=vm.vecElemNominal(fty);}
  else{vm.trapMsg(5,"returned a plan with an unsupported part");st.phase=3;return;}}
 // Of several items, one is the impl. The others are functions that the trait says it writes.
 if(many){
  const U*ih=(const U*)itemsBuf;
  if(!ih||itemDeclIdx<0||g.d[itemDeclIdx].tag!=Enum){vm.trapMsg(5,"missing DerivePlan.Items payload");st.phase=3;return;}
  const Decl&id=g.d[itemDeclIdx];
  for(U q=0;q<ih[1];q++){
   const U*it=vm.record(((const U*)ih[0])[q]);
   if(!it||unknown(U(it))||!PlanWriter::whole(id,it)){vm.trapMsg(5,"returned a malformed plan");st.phase=3;return;}
   int kind=int(it[1]);
   if(g.eq(id.fields[kind],"Fn"))continue;
   int at=vm.partOf(id,kind,"fns"),of=vm.partOf(id,kind,"trait_def"),self=vm.partOf(id,kind,"self_type");
   if(!g.eq(id.fields[kind],"Impl")||at<0||of<0||self<0||fnsBuf){vm.trapMsg(5,"returned an item that is not supported");st.phase=3;return;}
   PlanWriter see{vm,g.d[implIdx+1],id,id,nullptr,nullptr,0,nullptr,0,tysBuf?(U*)*(const U*)tysBuf:nullptr,tysBuf?((const U*)tysBuf)[1]:0,tyDeclIdx>=0?&g.d[tyDeclIdx]:nullptr,true,0,0};
   int from=id.types[kind];
   if(see.declAt(it[2+of-from])!=tk.trait||see.emitTy(it[2+self-from])!=Named+tk.target){vm.trapMsg(5,"returned an impl that is not supported");st.phase=3;return;}
   fnsBuf=vm.unwrapVec(id.params[at],it[2+at-from]);fnDeclIdx=vm.vecElemNominal(id.params[at]);}}
 if(!exprsBuf||!fnsBuf||exprDeclIdx<0||patDeclIdx<0||fnDeclIdx<0){vm.trapMsg(5,"returned a plan without the impl");st.phase=3;return;}
 const U*eh=(const U*)exprsBuf,*ph=(const U*)patsBuf,*fh=(const U*)fnsBuf;
 // Find Literal enum decl from ExprNode.Lit payload type.
 const Decl&ed=g.d[exprDeclIdx];
 int litTag=vm.findField(ed,"Lit");
 const Decl*litDecl=nullptr;
 if(litTag>=0&&ed.width(litTag)>=1){
  int ld=vm.unwrapNominal(ed.params[ed.types[litTag]]);
  if(ld>=0&&g.d[ld].tag==Enum)litDecl=&g.d[ld];}
 const U*th=(const U*)tysBuf;
 // ImplFn by name: what it says besides name and body must be something emitted code does.
 const Decl&fd=g.d[fnDeclIdx];
 int nameAt=vm.findField(fd,"name"),bodyAt=vm.findField(fd,"body");
 if(nameAt<0||bodyAt<0){vm.trapMsg(5,"returned a plan without the impl");st.phase=3;return;}
 U*fnItems=(U*)fh[0];U nFns=fh[1];
 // Counts or writes the functions among the items. False with an error.
 auto free=[&]{
  if(!many)return true;
  const Decl&id=g.d[itemDeclIdx];const U*ih=(const U*)itemsBuf;
  for(U q=0;q<ih[1];q++){
   const U*it=(const U*)((const U*)ih[0])[q];int kind=int(it[1]),from=id.types[kind],slot=-1;
   if(!g.eq(id.fields[kind],"Fn"))continue;
   auto get=[&](const char*lbl,int&ty)->U{int at=vm.partOf(id,kind,lbl);if(at<0){ty=0;return DeriveUnknown;}ty=id.params[at];return it[2+at-from];};
   int nameTy,parTy,retTy,needTy,modeTy,bodyTy;
   U name=get("name",nameTy),par=get("params",parTy),ret=get("return_type",retTy),need=get("needs",needTy),mode=get("overflow",modeTy),body=get("body",bodyTy);
   const U*ph=(const U*)vm.unwrapVec(parTy,par),*nh=(const U*)vm.unwrapVec(needTy,need);
   int pdecl=vm.vecElemNominal(parTy),od=vm.unwrapNominal(modeTy);
   if(vm.failed||!ph||!nh||nh[1]||ph[1]>MaxFields||pdecl<0||od<0||!vm.textAt(name)){vm.trapMsg(5,"wrote a function of a kind that is not supported");return false;}
   // The name is that of the target, a dot and one of those that the trait lists.
   for(int e=0;e<allOps-trOps;e++){
    const Token a=g.t[g.d[tk.target].name],b=g.t[g.d[implIdx+1+trOps+e].member];
    const char*z=(const char*)name+8;bool same=*(const U*)name==U(a.len+b.len+1);
    for(int k=0;same&&k<a.len;k++)same=z[k]==g.s[a.pos+k];
    for(int k=-1;same&&k<b.len;k++)same=z[a.len+1+k]==(k<0?'.':g.s[b.pos+k]);
    if(same)slot=trOps+e;}
   if(slot<0){vm.trapMsg(5,"wrote a function that its trait does not list");return false;}
   U m=PlanWriter::enumTag(vm,g.d[od],mode);
   if(m>=U(g.d[od].count)){vm.trapMsg(5,"returned a malformed plan");return false;}
   int i=implIdx+1+slot;Decl&op=g.d[i];DeriveOpPlan&pl=opPlans[tk.opBase-roundOpStart+slot];
   if(emitMode==0&&pl.needToks){vm.trapMsg(5,"wrote a function twice");return false;}
   op.count=int(ph[1]);
   PlanWriter em{vm,op,ed,g.d[patDeclIdx],litDecl,(U*)eh[0],eh[1],patsBuf?(U*)*(const U*)patsBuf:nullptr,patsBuf?((const U*)patsBuf)[1]:0,
    th?(U*)th[0]:nullptr,th?th[1]:0,tyDeclIdx>=0?&g.d[tyDeclIdx]:nullptr,emitMode==0,emitMode?pl.strOff:0,emitMode?pl.tokOff:0};
   em.params=(const U*)ph[0];em.paramDecl=&g.d[pdecl];
   if(!em.run(body)){vm.trapMsg(5,"failed to write a function");return false;}
   if(emitMode==0){pl.needStrs=em.strCur;pl.needToks=em.tokCur;pl.at=g.t[tk.token].pos;continue;}
   int base=pl.tokOff;op.muts=op.moves=0;
   for(int k=0;k<op.count;k++){
    const U*rec=em.rec(em.params[k]);if(!rec)return false;
    int cv=vm.findField(*em.paramDecl,"convention"),cd=cv<0?-1:vm.unwrapNominal(em.paramDecl->types[cv]);
    U how=cd<0?~0ull:PlanWriter::enumTag(vm,g.d[cd],rec[1+cv]);
    if(how>=U(cd<0?0:g.d[cd].count)){em.malformed();return false;}
    if(g.eq(g.d[cd].fields[how],"Move"))op.moves|=1ull<<k;
    else if(!g.eq(g.d[cd].fields[how],"Read"))op.muts|=1ull<<k;
    op.fields[k]=base+k;op.types[k]=em.emitTy(em.field(*em.paramDecl,rec,"ty"));
    if(holds(g,op.types[k],true))op.views|=1ull<<k;}
   op.ret=em.emitTy(ret);if(em.err)return false;
   if(holds(g,op.ret,true))op.views|=1ull<<ViewNamed;
   if(g.eq(g.d[od].fields[m],"Wrap"))op.flags|=Wraps;
   // The errors are those of its code. Only one that is made in place is read here.
   for(int z=base+op.count;z<em.tokCur;z++){
    int w=g.k(z)=='?'?W("try"):g.word(z);
    if(w==W("try")){vm.trapMsg(5,"wrote a function that handles or passes on errors, which is not supported");return false;}
    if(w!=W("fail"))continue;
    int e=g.meant(z+1);
    if(e<0||(g.d[e].tag!=Struct&&g.d[e].tag!=Enum)||g.d[e].generics||(g.k(z+2)!='{'&&g.k(z+2)!='.')||(op.fails&&g.types.a(op.fails)!=Named+e)){
     vm.trapMsg(5,"wrote a function with an error that is not supported");return false;}
    if(!op.fails)op.fails=g.types.make(Cons,Named+e,0);
    op.fallible=true;}
   if(!parsePlan(vm,i,base+op.count,em.tokCur,top))return false;}
  return true;};
 if(emitMode==0){
  for(U fi=0;fi<nFns;fi++){
   const U*ifn=(const U*)fnItems[fi];if(!vm.record(U(ifn))||unknown(U(ifn))||ifn[0]!=U(fd.count)){vm.trapMsg(5,"invalid ImplFn");st.phase=3;return;}
   U fnName=ifn[1+nameAt];
   U bodyExpr=ifn[1+bodyAt];
   for(int k=0;k<fd.count;k++){
    if(k==nameAt||k==bodyAt||g.eq(fd.fields[k],"always_inline"))continue; // a hint, no meaning of its own
    int od=vm.unwrapNominal(fd.types[k]);
    U m=od>=0&&g.d[od].tag==Enum?PlanWriter::enumTag(vm,g.d[od],ifn[1+k]):~0ull;
    if(!g.eq(fd.fields[k],"overflow")||m>=U(g.d[od].count)||!(g.eq(g.d[od].fields[m],"Default")||g.eq(g.d[od].fields[m],"Trap")||g.eq(g.d[od].fields[m],"Wrap"))){
     vm.trapMsg(5,"asked for a function mode that is not supported");st.phase=3;return;}}
   int opSlot=-1;
   for(int k=0;k<trOps;k++)if(vm.strEqTok(fnName,g.d[implIdx+1+k].name)){opSlot=k;break;}
   if(opSlot<0){vm.trapMsg(5,"unknown trait method in DerivePlan");st.phase=3;return;}
   int opIdx=implIdx+1+opSlot;
   PlanWriter em{vm,g.d[opIdx],ed,g.d[patDeclIdx],litDecl,(U*)eh[0],eh[1],ph?(U*)ph[0]:nullptr,ph?ph[1]:0,
    th?(U*)th[0]:nullptr,th?th[1]:0,tyDeclIdx>=0?&g.d[tyDeclIdx]:nullptr,true,0,0};
   if(!em.run(bodyExpr)){vm.trapMsg(5,"failed to count expression");st.phase=3;return;}
   DeriveOpPlan&pl=opPlans[tk.opBase-roundOpStart+opSlot];
   if(pl.needToks){vm.trapMsg(5,"wrote a trait method twice");st.phase=3;return;}
   pl.needStrs=em.strCur;pl.needToks=em.tokCur;pl.at=g.t[tk.token].pos;}
  for(int k=0,left=false;k<trOps;k++){
   if(opPlans[tk.opBase-roundOpStart+k].needToks>0){
    if(left){vm.trapMsg(5,"left out a trait method before one that it wrote, which is not supported");st.phase=3;return;}
    continue;}
   if(!g.d[tk.trait+1+k].standard()){vm.trapMsg(5,"missing trait method in DerivePlan");st.phase=3;return;}
   left=true;}
  if(!free()){st.phase=3;return;}
  st.phase=2;return;}
 // The count went through. Whatever fails from here on leaves bodies that trap.
 auto trapBodies=[&]{for(int k=1;k<=allOps;k++){Function&f=g.f[implIdx+k];f.nn=f.root=1;f.tree[1]={Assert,tk.token,0,0,0,0,0};}};
 for(U fi=0;fi<nFns;fi++){
  const U*ifn=(const U*)fnItems[fi];if(!vm.record(U(ifn))||unknown(U(ifn))||ifn[0]!=U(fd.count)){vm.trapMsg(5,"invalid ImplFn");trapBodies();st.phase=3;return;}
  U fnName=ifn[1+nameAt];
  U bodyExpr=ifn[1+bodyAt];
  int opSlot=-1;
  for(int k=0;k<trOps;k++)if(vm.strEqTok(fnName,g.d[implIdx+1+k].name)){opSlot=k;break;}
  if(opSlot<0){vm.trapMsg(5,"unknown trait method in DerivePlan");trapBodies();st.phase=3;return;}
  const DeriveOpPlan&pl=opPlans[tk.opBase-roundOpStart+opSlot];
  int opIdx=implIdx+1+opSlot;
  PlanWriter em{vm,g.d[opIdx],ed,g.d[patDeclIdx],litDecl,(U*)eh[0],eh[1],ph?(U*)ph[0]:nullptr,ph?ph[1]:0,
    th?(U*)th[0]:nullptr,th?th[1]:0,tyDeclIdx>=0?&g.d[tyDeclIdx]:nullptr,false,pl.strOff,pl.tokOff};
  if(!em.run(bodyExpr)){vm.trapMsg(5,"failed to emit expression");trapBodies();st.phase=3;return;}
  if(!parsePlan(vm,opIdx,pl.tokOff,em.tokCur,top)){trapBodies();st.phase=3;return;}
  int mode=vm.findField(fd,"overflow"),od=mode<0?-1:vm.unwrapNominal(fd.types[mode]);
  if(od>=0&&g.eq(g.d[od].fields[PlanWriter::enumTag(vm,g.d[od],ifn[1+mode])],"Wrap"))g.d[opIdx].flags|=Wraps;}
 // What the trait has a default body for can be left out, see supplied(). The last functions then belong to no
 // impl, and no name finds them.
 for(int k=trOps;k&&!g.f[implIdx+k].root;k--){
  Function&f=g.f[implIdx+k];f.nn=f.root=1;f.tree[1]={Assert,tk.token,0,0,0,0,0};
  Decl&op=g.d[implIdx+k];op.owner=-1;op.member=op.name;op.space=~U(0);
  g.d[implIdx].ops=k-1;}
 if(!free())trapBodies();
 for(int k=trOps+1;k<=allOps;k++)if(!g.f[implIdx+k].root){
  vm.trapMsg(5,"did not write a function that its trait lists");trapBodies();break;}
 st.phase=3;}

// Marks in seen every item of the request that main can reach over the references that the emitted code
// follows, see externalRef. Cached items refer to none of them. Runs only when a derive has failed. A table of an impl reaches all its functions, as in Blood: a bound needs the impl,
// whether or not it is called through.
KERNEL void reachDerives(Job g,unsigned*seen,int*queue,int*count){
 if(g.r->error)return;
 int lane=threadIdx.x,lanes=blockDim.x,base=g.base,nf=g.r->nf;
 auto mark=[&](int i){
  if(i<base||i>=nf)return;
  unsigned bit=1u<<((i-base)&31);
  if(!(atomicOr(seen+((i-base)>>5),bit)&bit))queue[atomicAdd(count,1)]=i;};
 if(!lane)mark(g.r->entry);
 __shared__ int end;
 for(int first=0;;){
  __syncthreads();
  if(!lane)end=*count;
  __syncthreads();
  int limit=end;
  if(first==limit)return;
  for(;first<limit;first++){
   int i=queue[first];
   const Decl&d=g.d[i];
   if(d.tag==Impl||d.tag==Layer)for(int k=1+lane;k<=d.ops;k+=lanes)mark(i+k);
   const Function&f=g.f[i];
   if(f.ir)for(int k=lane;k<f.no;k+=lanes)
    if(Op u=f.ir[k];externalRef(u.op))mark(u.a);}}}
