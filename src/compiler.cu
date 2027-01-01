#include "common.cuh"
#include "tree.cuh"
#include "arena.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_scope.cuh"
#include "lower_fork.cuh"
#include "lower_trait.cuh"
#include "own.cuh"
#include "totality.cuh"
#include "x86.cuh"
#include "kept.cuh"
#include <iostream>
#include <vector>
#include <algorithm>
#include <fstream>
#include <sstream>
#include <cstring>
#include <filesystem>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
using std::string;
static const char* errors[]={"ok","unterminated literal or invalid byte","unbalanced delimiter","syntax","type mismatch","unsupported item or item limit","invalid or missing main","duplicate item","arena or nesting limit","service or failure mismatch","unknown name","use of a moved value","cannot move out of a read parameter","value changed while a view of it is live","borrowed view escapes","argument aliases a place the call changes","mut parameter left moved-out at exit","linear value not consumed","internal error: inconsistent machine code offsets","totality violation","scope requires a std.tasks.Tasks provider in a supported context","fork requires a supported task worker","worker requires exactly one compute() -> u64"};
// Page-locked, so transfers skip the driver's bounce buffer.
struct Staging{
 char*data=nullptr;size_t cap=0;
 char*reserve(size_t n,size_t keep=0){
 if(n>cap){
 char*old=data;cap=n+n/4;GPU(cudaMallocHost(&data,cap));
 if(old){memcpy(data,old,keep);GPU(cudaFreeHost(old));}}
 return data;}
};
constexpr size_t MaxSource=128<<20;
constexpr size_t LibraryCode=16<<20; // room for the library functions one program uses
static Staging source,binary;
static std::vector<int> starts; // where each file of the request begins
// What every program knows. enum Prelude in types.cuh lists the item positions. A library may declare
// these items again: the first one counts, so both spellings of a name mean the same item.
static const char prelude[]=
 "@derive(Eq,Copy)enum std.sys.IoKind{NotFound,Denied,Exists,NotDir,IsDir,Invalid,Other{code:i32},NotEmpty,TimedOut,BrokenPipe,UnexpectedEof,WouldBlock,NotPermitted}"
 "@derive(Eq)struct std.sys.IoError{kind:std.sys.IoKind,path:str}@prelude @derive(Eq,Show,Copy)struct std.Malformed{at:u64}"
 "@prelude enum std.Ordering{Less,Equal,Greater}@prelude trait std.Eq{fn eq(a:Self,b:Self)->bool}@prelude trait std.Ord{fn cmp(a:Self,b:Self)->Ordering;fn unordered(v:Self)->bool}@prelude trait std.Clone{fn clone(a:Self)->Self}struct std.Range{cur:u64,end:u64}"
 "@prelude enum std.Option<T>{None,Some{value:T}}@prelude enum std.Result<T,E>{Ok{value:T},Err{error:E}}\n";
// What the server keeps on the card between requests: the text, tokens, items, names and types of
// everything loaded before the first one. Requests only read it, and continue behind it.
static struct{int bytes=0,tokens=0,items=0,names=0,types=0;U writers=0;bool linear=false;std::vector<int> files;}kept;
// Appends every file and a newline after each. Returns the size, or 0 after reporting an error.
size_t load(const std::vector<string>&args){
 size_t n=0;starts.clear();
 for(size_t i=1;i<args.size();i++){
 int fd=open(args[i].c_str(),O_RDONLY|O_CLOEXEC);struct stat st{};
 if(fd<0||fstat(fd,&st)){std::cerr<<"cannot open "<<args[i]<<"\n";if(fd>=0)close(fd);return 0;}
 source.reserve(n+st.st_size+2,n);starts.push_back(n);
 for(;;){
 ssize_t got=read(fd,source.data+n,source.cap-n-2);
 if(got<0){std::cerr<<"cannot read "<<args[i]<<"\n";close(fd);return 0;}
 if(!got)break;
 n+=got;
 if(n>MaxSource){std::cerr<<"128 MiB input limit\n";close(fd);return 0;}
 if(source.cap-n<=2)source.reserve(2*source.cap,n);}
 close(fd);source.data[n++]='\n';}
 return n;}
// The other functions wait here until main runs, or they would take every core first and main would
// wait for one of them to finish. Never longer than 50 us.
D inline U nanoseconds(){U t;asm volatile("mov.u64 %0,%%globaltimer;":"=l"(t));return t;}
KERNEL void headStart(const volatile bool*started){U t=nanoseconds();while(!*started&&nanoseconds()-t<50000);}
// Brings the first n bytes of source.data, which hold the files in starts, up to allocated IR, and
// if `measured` up to the length of their code. `checking` stops after the ownership check. Function bodies go to `bodies`. Leaves the number
// of items in count. False with an error in r.
bool analyse(int n,Job&g,int&count,Buffer&bodies,Report&r,bool measured,bool checking,U growth,int minimum,bool together){
 static Buffer input,tokens,members,report,decl,func,output,heads,table;
 // The text of a request starts at a multiple of 8, so words of it can be read at once.
 int P=kept.bytes,T=kept.tokens,I=kept.items;
 int cap=n/8+1,files=(n+4)&~3,total=kept.files.size()+starts.size(),bytes=files+total*sizeof(int);
 // Expanded operations can outgrow the source-based code estimate as well.
 // Keep the same upper bound below the data segment on every replay.
 int room=std::min<size_t>(Heap-Base-4096,size_t(n)*64+65536+growth+(library.items?LibraryCode:0)),names=0;
 // File starts travel behind the text, in the same upload.
 int*where=(int*)(source.reserve(bytes,n+1)+files);
 std::copy(kept.files.begin(),kept.files.end(),where);
 for(size_t j=0;j<starts.size();j++)where[kept.files.size()+j]=P+starts[j];
 char*s=input.grow<char>(P+bytes+8,P);
 Token*t=tokens.grow<Token>(T+n+Before+After,T?T+Before:0)+Before;
 Source text{s,t,report.get<RequestReport>(1),heads.get<int>(cap)-I,(int*)(s+P+files),P+n,cap,total,I,T,P};
 Source part=text;part.s+=P;part.t+=T;part.n=n; // what the frontend reads
 GPU(cudaMemcpy(part.s,source.data,bytes,cudaMemcpyHostToDevice));
 auto reset=[&]{r={};r.writers=kept.writers;r.entry=checking?CheckPackage:-1;GPU(cudaMemcpy(text.r,&r,sizeof r,cudaMemcpyHostToDevice));};
 reset(); // a blocking copy, so before the device timer starts
 if(!growth&&minimum==MinTypeSlots){profile.host("upload");profile.mark("begin");}else profile.retry();
 // Waiting for the exact item count idles the device, so only sources too large for buffers
 // sized by the most items that fit do it.
 bool exact=n>4<<20;
 // Special strings or deep nesting need the full pass. Reuse the previous string mode.
 static bool special=false;
 // A large library is likely to contain a raw, byte or block string.
 // Start with the full lexer to avoid scanning the entire library twice.
 if(!I&&exact)special=true;
 count=1;
 for(;;){
 frontend(part,special);
 if(exact){
 // The frontend runs in a separate CUDA module. Ask for the first compiler
 // kernel while it runs, before waiting for the item count below.
 if(!I){cudaFuncAttributes attr;GPU(cudaFuncGetAttributes(&attr,items));}
 GPU(cudaMemcpy(&r,text.r,sizeof r,cudaMemcpyDeviceToHost));
 if(!r.error)text.cap=cap=std::max(1,r.nf-I);}
 if(!exact||!r.error){
 names=tableSize(cap);int*slot=table.grow<int>(kept.names+names,kept.names);
 g=Job{text,decl.grow<Decl>(I+cap,I),func.grow<Function>(I+cap,I),checking?nullptr:output.get<unsigned char>(room),room,{slot+kept.names,names-1},reserveTypes(n,I+cap,text.r,P,kept.types,minimum)};
 // See place() in tree.cuh.
 static int*home=nullptr;
 int*pool=members.grow<int>(MemberLists*size_t(T+n+After),MemberLists*size_t(T));
 if(I&&pool!=home)rebase<<<(I+63)/64,64>>>(g.d,pool-home,I);
 home=pool;
 if(I)g.names.kept=kept.names|(library.items>0);
 items<<<(cap+63)/64,64>>>(g,pool);
 profile.mark("items");
 count=allot(g,exact?r.nt:-1,r,bodies,growth!=0);}
 if(special||!r.special)break;
 special=true;profile.retry();reset();}
 special=r.special;
 if(r.error)return false;
 // Functions sharing a warp diverge and wait for each other, so small programs pack only two. One
 // alone is slower: the stack is laid out for 32 lanes, so each word it saves fills a cache line.
 // Past the warps the card can hold at once, dense packing wins. Measured crossover: between 1060
 // and 2048 functions.
 bool laws=(r.features&FeatureLaws)||!g.base;
 bool small=count<=1280;
 int lanes=small?2:64,blocks=(count+lanes-1)/lanes;
 // One head and one seed per declaration, at most one edge per type
 // name in the source. No retained declaration is changed by an app.
 static Buffer payloads;
 int2*graph=(r.features&HasPayloadTypes)&&(kept.linear||(r.features&HasLinearType))?
     payloads.get<int2>(2*count+r.nt-g.from):nullptr;
 profile.mark("allot");
 signatures<<<blocks,lanes>>>(g);
 profile.mark("signatures");
 if(graph){payloadGraph<<<1,64>>>(g,graph);profile.mark("payloadGraph");}
 if(small){
 parse<<<blocks,lanes>>>(g,Everyone);
 if(r.features&FeatureLayouts)finishLayouts(g,count);
 profile.mark("parse");
 resolve<<<blocks,lanes>>>(g,Everyone);
 if(laws)checkLaws(g,count);
 profile.mark("resolve");
 own<<<blocks,lanes>>>(g,Everyone);
 profile.mark("own");
 if(checking)return true;
 allocateWarp<<<count,32>>>(g,Everyone);
 profile.mark("allocate");
 if(measured){
 generate<<<count,64>>>(g);
 profile.mark("generate");}
 }else{
 // A long main goes from parse to generate on its own, beside the others. Its resolve reads what
 // parse finds in them, such as the rules of refined types. None of them needs main. A short main
 // takes no longer than any other function, and would not make up for the time the streams cost.
 // The one lane that reads it comes with idle ones that fill the registers of a whole core. Other
 // blocks there would push its stack out of the cache.
 constexpr int Crowd=1024,Long=128;
 const bool beside=r.main>=Long&&!checking&&!together;const int most=beside?Others:Everyone;
 static cudaStream_t side=nullptr;static cudaEvent_t ready,open,parsed,done;
 if(beside){
 if(!side){
 GPU(cudaStreamCreateWithPriority(&side,cudaStreamNonBlocking,-5));
 for(auto*e:{&ready,&open,&parsed,&done})GPU(cudaEventCreateWithFlags(e,cudaEventDisableTiming));}
 // The default stream does not wait for this one by itself.
 GPU(cudaEventRecord(ready));GPU(cudaStreamWaitEvent(side,ready));
 GPU(cudaEventRecord(open,side));
 parse<<<1,Crowd,0,side>>>(g,Main);
 GPU(cudaStreamWaitEvent(nullptr,open));headStart<<<1,1>>>(&text.r->started);}
 parse<<<blocks,lanes>>>(g,most);
 // main cannot be generic, so only the ordinary stream adds edges.
 if(r.features&FeatureLayouts)finishLayouts(g,count);
 profile.mark("parse");
 if(beside){
 GPU(cudaEventRecord(parsed));GPU(cudaStreamWaitEvent(side,parsed));
 resolve<<<1,Crowd,0,side>>>(g,Main);
 if(laws)GPU(cudaEventRecord(done,side));}
 if(laws)resolve<<<blocks,lanes>>>(g,most);
 if(laws){
 // The proof pass borrows pc between resolve and own on both streams.
 if(beside)GPU(cudaStreamWaitEvent(nullptr,done));
 checkLaws(g,count);
 if(beside){GPU(cudaEventRecord(parsed));GPU(cudaStreamWaitEvent(side,parsed));}}
 if(beside){
 own<<<1,1,0,side>>>(g,Main);
 allocateWarp<<<1,32,0,side>>>(g,Main);
 if(measured)generateWarp<<<1,32,0,side>>>(g,Main);
 GPU(cudaEventRecord(done,side));}
 if(!laws)resolve<<<blocks,lanes>>>(g,most);
 profile.mark("resolve");
 own<<<blocks,lanes>>>(g,most);
 profile.mark("own");
 if(checking)return true;
 allocate<<<blocks,lanes>>>(g,most);
 profile.mark("allocate");
 if(measured){
 generateWarp<<<count,32>>>(g,most);
 profile.mark("generate");}
 if(beside){
 GPU(cudaStreamWaitEvent(nullptr,done));
 profile.mark("main");}}
 return true;}
// Read the counter only on exhaustion. All parse and lowering workers contribute
// before the normal final report download, including the side stream.
static bool retryArena(const Job&g,Report&r,U&growth){
 if(!(r.special&GrowBody))return false;
 bool shortStage=r.pos==LastParse||r.pos==LastResolve||r.pos==LastOwn;
 if(r.error&&!shortStage&&!r.typesFull)return false;
 RequestReport rep;
 GPU(cudaMemcpy(&rep,static_cast<RequestReport*>(g.r),sizeof rep,cudaMemcpyDeviceToHost));
 if(!rep.growth||rep.growth>LowerGrowthLimit-growth){
 // A kept item already carries its own failure. Unrelated items survive.
 if(shortStage)r.pos=rep.firstShort;
 return false;}
 if(getenv("BLOOD_ARENA_LOG"))fprintf(stderr,"retry %s: %llu additional bytes, first at %d\n",r.pos==LastParse?"parse":r.pos==LastOwn?"owning":"lowering",rep.growth,rep.firstShort-g.bytes);
 growth+=rep.growth;return true;}
// Both capacity signals arrive in the normal final report. Retain body
// shifts across table growth and the enlarged table across body retries.
// A library has a fixed table. Only application slots can grow, once.
template<class Finish>
static bool runRequest(int n,Job&g,int&count,Buffer&bodies,Report&r,bool measured,bool checking,Finish finish){
 U growth=0;int minimum=MinTypeSlots;bool together=false;
 for(;;){
 if(!analyse(n,g,count,bodies,r,measured,checking,growth,minimum,together))return false;
 finish();
 bool table=r.typesFull&&g.base&&minimum==MinTypeSlots&&g.types.mask+1<int(MaxSource/16);
 if(r.typesFull&&!table)return true;
 bool arena=retryArena(g,r,growth);
 // A deferred body expansion already changed its per-item shifts. Never
 // replay those shifts without charging their full allocation.
 if(!arena&&(r.special&GrowBody))return true;
 // Once with main after the functions it calls, see ownBody().
 bool again=r.error&&r.features&Doubtful&&!together;
 if(!arena&&!table&&!again)return true;
 together|=again;
 if(table)minimum=std::min(4*(g.types.mask+1),int(MaxSource/16));}}
// Synthesizes shared/recursive clone functions into each requested Struct/Enum's g.f[decl] slot, beside the defaults of its fields.
// Launched only when Report.needClone > 0 (zero launches and zero memory on ordinary programs).
KERNEL void markClones(Job g){
 INDEX+g.base;if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!(d.flags&NeedClone)||(d.flags&HasCloneFn))return;
 Report localReport;Lower l{g,nullptr,&d,0,nullptr,0,0};
 if(!l.worker(localReport,true,Alone))return;
 l.enter(i);markCloneClosure(l,i);}
KERNEL void markLibraryClones(Job g){
 INDEX+g.base;if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];
 if(d.generics||(d.tag!=Struct&&d.tag!=Enum)||(d.flags&(Linear|NeedClone|HasCloneFn))||d.failure)return;
 Report localReport;Lower l{g,nullptr,&d,0,nullptr,0,0};
 if(!l.worker(localReport,true,Alone))return;
 l.enter(i);
 if(clonableKind(l,Named+i)==2)requestCloneFn(l,i);}
KERNEL void emitClones(Job g,char*base,int stride,int maxSlots,int*cursor){
 INDEX+g.base;if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!(d.flags&NeedClone)||(d.flags&HasCloneFn))return;
 if(g.r->needClone>maxSlots)return; // all workers see the same number
 int slot=atomicAdd(cursor,1);
 if(slot>=maxSlots){g.fail(8,d.name);return;}
 char*p=base+U(slot)*U(stride);
 int maxOps=(stride-64*int(sizeof(Local))-64*int(sizeof(int)))/int(sizeof(Op)+sizeof(int));
 Function own{};own.ops=maxOps;own.names=64;
 // The slot holds the defaults of its fields already, which later calls copy, see Lower::fetch.
 own.tree=g.f[i].tree;own.nodes=g.f[i].nodes;
 own.ir=(Op*)p;p+=U(maxOps)*sizeof(Op);
 own.locals=(Local*)p;p+=64*sizeof(Local);
 own.pc=(int*)p;p+=U(maxOps+1)*sizeof(int);
 own.scope=(int*)p;
 Report localReport;Lower l{g,&own,&d,0,own.scope,0,0};
 if(!l.worker(localReport,true,Alone))return;
 if(g.keeps())localReport.own=&d.failure;
 l.enter(i);
 int paramId=l.bind(-1,Named+i);
 l.emit(Load,paramId);
 l.emittingClone=true;
 cloneDeep(l,Named+i,d.name,0);
 l.emit(Ret);
 if(localReport.error)own.no=0;
 g.f[i]=own;}
KERNEL void allocateClones(Job g,int maxSlots){
 int i=g.base+blockIdx.x;
 if(!blockIdx.x&&!threadIdx.x&&g.r->needClone<=maxSlots)g.r->needClone=0; // the stages behind may run
 if(g.r->error||g.r->needClone>maxSlots)return; // nothing was built
 if(i>=g.r->nf||!(g.d[i].flags&NeedClone)||(g.d[i].flags&HasCloneFn)||!g.f[i].no)return;
 __syncwarp();
 if(!threadIdx.x)g.d[i].flags|=HasCloneFn;
 __syncwarp();
 allocateFor(g,i);}
// The host does not wait here: each round trip costs as much as a stage. markClones finds more types than the `known`
// ones, so there is room for some. If that is too little, nothing is built, needClone keeps the full number, and the
// caller, who reads the report anyway, comes again with it.
inline void buildClones(Job g,int count,Buffer&bodies,int known){
 static Buffer cur;
 constexpr int Stride=32768;
 int blocks=(count+63)/64,slots=std::max(known,64);
 int*cursor=cur.get<int>(1);
 char*base=bodies.get<char>(size_t(slots)*Stride);
 markClones<<<blocks,64>>>(g);
 GPU(cudaMemsetAsync(cursor,0,sizeof(int)));
 emitClones<<<blocks,64>>>(g,base,Stride,slots,cursor);
 allocateClones<<<count,32>>>(g,slots);}
// Compiles the prelude and the files of a library, and keeps them for all later requests. A file the
// frontend cannot read is left out. BLOOD_LIBRARY_LOG names a file for everything that failed.
void keep(std::vector<string> files){
 static Buffer bodies,cloneBodies;
 // Pin the library input once. Growing it file by file pins a new buffer,
 // copies the prefix and unpins the old one on every growth. Sizes are a
 // hint only: load() still checks the open files and can grow the buffer.
 if(!files.empty()){
 size_t hint=sizeof prelude+16+sizeof(int); // padding and the prelude's file offset
 for(const auto&file:files){
 std::error_code ec;auto bytes=std::filesystem::file_size(file,ec);
 constexpr size_t extra=1+sizeof(int); // newline and file offset
 if(ec||bytes>MaxSource||hint+extra+bytes>MaxSource){hint=0;break;}
 hint+=extra+bytes;}
 if(hint)source.reserve(hint,0);}
 std::ofstream log;if(const char*to=getenv("BLOOD_LIBRARY_LOG"))log.open(to);
 for(;;){
 std::vector<string>args{""};args.insert(args.end(),files.begin(),files.end());
 const int start=sizeof prelude-1;
 int n=files.empty()?0:load(args);if(!files.empty()&&!n)exit(2);
 source.reserve(n+start+16,n);memmove(source.data+start,source.data,n);memcpy(source.data,prelude,start);
 if(files.empty())starts.clear();
 for(int&x:starts)x+=start;
 starts.insert(starts.begin(),0);n+=start;
 while(n%8)source.data[n++]='\n';
 Job g;int count;Report r{};
 bool fine=runRequest(n,g,count,bodies,r,false,false,[&]{
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));});
 if(r.error){
 int at=std::upper_bound(starts.begin(),starts.end(),r.where())-starts.begin()-1;
 if(at<1||fine){std::cerr<<"the library does not load: "<<errors[r.error]<<" at byte "<<r.where()<<"\n";exit(2);}
 if(log)log<<files[at-1]<<":"<<std::count(source.data+starts[at],source.data+r.where(),'\n')+1<<": left out: "<<errors[r.error]<<"\n";
 files.erase(files.begin()+at-1);continue;}
 if(!files.empty()){
 markLibraryClones<<<(count+63)/64,64>>>(g);
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}
 while(r.needClone&&!r.error){
 buildClones(g,count,cloneBodies,r.needClone);
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));}
 // The prelude alone names nothing that a request would have to follow.
 if(!files.empty())linkLibrary(g,r.nt,r.nf);
 std::vector<U>failed(r.nf);std::vector<Decl>items;
 if(!files.empty()){
 GPU(cudaMemcpy(failed.data(),library.errors,r.nf*sizeof(U),cudaMemcpyDeviceToHost));
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));
 if(r.error){std::cerr<<"the library does not link: "<<errors[r.error]<<" at byte "<<r.where()<<"\n";exit(2);}
 int own=0,all=0;std::vector<U>blocked(r.nf);
 GPU(cudaMemcpy(blocked.data(),library.blocked,r.nf*sizeof(U),cudaMemcpyDeviceToHost));
 for(int j=0;j<r.nf;j++){
 all+=blocked[j]!=0;if(!failed[j])continue;
 own++;int pos=failed[j]>>32,at=std::upper_bound(starts.begin(),starts.end(),pos)-starts.begin()-1;
 if(!log||at<0)continue;
 const char*a=source.data+pos,*b=a;while(b<source.data+n&&*b!='\n'&&b-a<60)b++;
 log<<(at?files[at-1]:"prelude")<<":"<<std::count((const char*)source.data+starts[at],a,'\n')+1<<": "<<errors[unsigned(failed[j])]<<": "<<string(a,b)<<"\n";}
 // What each other unusable item is waiting for.
 if(log){
 auto line=[&](std::ostream&to,int pos){
 int at=std::upper_bound(starts.begin(),starts.end(),pos)-starts.begin()-1;
 to<<(at?files[at-1]:"prelude")<<":"<<std::count((const char*)source.data+starts[at],(const char*)source.data+pos,'\n')+1;};
 std::vector<Token>tokens(r.nt);items.resize(r.nf);
 GPU(cudaMemcpy(tokens.data(),g.t,r.nt*sizeof(Token),cudaMemcpyDeviceToHost));
 GPU(cudaMemcpy(items.data(),g.d,r.nf*sizeof(Decl),cudaMemcpyDeviceToHost));
 for(int j=0;j<r.nf;j++)if(blocked[j]&&!failed[j]){
 line(log,tokens[items[j].name].pos);log<<": waits for ";line(log,blocked[j]>>32);log<<"\n";}}
 if(log)log<<files.size()<<" files, "<<r.nf<<" items, "<<own<<" failed, "<<all<<" unusable\n";}
 kept.linear=r.features&HasLinearType;kept.writers=r.writers;kept.files=starts;kept.bytes=n;kept.tokens=r.nt+After;kept.items=r.nf;kept.names=g.names.mask+1;kept.types=g.types.mask+1;
 return;}}
int compile(const std::vector<string>&args){
 if(args.size()<2){std::cerr<<"usage: blood-gpu [--profile] [--std DIR] (OUTPUT | --check) INPUT.blood [...] or --server (tab-separated requests)\n";return 2;}
 const bool checking=args[0]=="--check";
 profile.start();
 int n=load(args);if(!n)return 2;
 profile.host("read");
 Job g;int count;Report r;
 bool fine=runRequest(n,g,count,scratch,r,!library.items&&!checking,checking,[&]{
 static Buffer cloneScratch;
 if(library.items){
 // Retained clone bodies already exist. With no local target, allot supplied
 // everything publishUsed needs, so enqueue reach without a host round trip.
 if(r.features&LocalCloneTarget)GPU(cudaMemcpy(&r,g.r,sizeof(r),cudaMemcpyDeviceToHost));
 while(r.needClone&&!r.error){
 buildClones(g,count,cloneScratch,r.needClone);
 GPU(cudaMemcpy(&r,g.r,sizeof(r),cudaMemcpyDeviceToHost));
 profile.mark("clones");}
 ReachList list{};
 if(!r.error)list=publishUsed(g,count,r.nt-kept.tokens+1,checking);
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof(r),cudaMemcpyDeviceToHost));
 if(!r.error&&(r.features&ReachedWorker))publishWorker(g,list,r,checking);}
 else{
 if(!checking){
 layout<<<1,256>>>(g);
 profile.mark("layout");
 publish<<<count,count<=1280?64:32>>>(g);
 profile.mark("publish");}
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof(r),cudaMemcpyDeviceToHost));
 // The stages above did nothing if a clone function was missing, see Report::idle.
 while(r.needClone&&!r.error){
 // A second publication must not overwrite the first pass in profile JSON.
 buildClones(g,count,cloneScratch,r.needClone);
 profile.mark("clones");
 if(!checking){
 // layout replaced the helper flags with the first ELF length. Measure them afresh.
 GPU(cudaMemsetAsync(&g.r->bytes,0,sizeof(g.r->bytes)));
 generateWarp<<<count,32>>>(g,Everyone);
 profile.mark("generate2");
 layout<<<1,256>>>(g);
 profile.mark("layout2");
 publish<<<count,count<=1280?64:32>>>(g);
 profile.mark("publish2");}
 GPU(cudaGetLastError());
 GPU(cudaMemcpy(&r,g.r,sizeof(r),cudaMemcpyDeviceToHost));}}
 });
 if(!fine){std::cerr<<errors[r.error]<<" at byte "<<r.where()-kept.bytes<<"\n";return 1;}
 profile.host("compile");
 if(r.error){std::cerr<<errors[r.error]<<" at byte "<<r.where()-kept.bytes<<"\n";return 1;}
 if(checking){profile.print();return 0;}
 char*bin=binary.reserve(r.bytes);GPU(cudaMemcpy(bin,g.out,r.bytes,cudaMemcpyDeviceToHost));
 profile.host("download");
 string temp=args[0]+".XXXXXX";int fd=mkstemp(temp.data());
 if(fd<0){perror("output");return 2;}
 bool ok=write(fd,bin,r.bytes)==r.bytes&&fchmod(fd,0755)==0;
 if(close(fd)||!ok||rename(temp.c_str(),args[0].c_str())){perror("publish");unlink(temp.c_str());return 2;}
 profile.host("write");profile.print();
 return 0;}
// One request too large for the card must not end the server.
int attempt(const std::vector<string>&args){
 try{return compile(args);}
 catch(const std::bad_alloc&){std::cerr<<"out of memory\n";return 2;}}
int main(int argc,char**argv){
 // Reserved for every hardware thread. The deepest accepted programs need between 12 and 16 KiB.
 GPU(cudaDeviceSetLimit(cudaLimitStackSize,StackBytes));
 bool timed=argc>1&&string(argv[1])=="--profile";if(timed){argc--;argv++;}
 // --std DIR: every program may use the library below DIR.
 std::vector<string> files;
 if(argc>2&&string(argv[1])=="--std"){
 std::filesystem::path root(argv[2]);
 for(auto&e:std::filesystem::recursive_directory_iterator(root,std::filesystem::directory_options::follow_directory_symlink)){
 string f=e.path();auto rel=e.path().lexically_relative(root);
 if(f.size()>6&&f.substr(f.size()-6)==".blood"&&rel!="package.blood"&&rel!="workspace.blood"&&f.find("_tests.blood")==string::npos&&f.find("_fixture")==string::npos)files.push_back(f);}
 std::sort(files.begin(),files.end());argc-=2;argv+=2;}
 // The library is loaded before the first request. A full card ends the server here, with the same words as later.
 try{keep(files);}
 catch(const std::bad_alloc&){std::cerr<<"out of memory\n";return 2;}
 profile.on=timed;
 if(argc!=2||string(argv[1])!="--server")return attempt({argv+1,argv+argc});
 string line;
 while(std::getline(std::cin,line)){
 std::istringstream in(line);std::vector<string>args;
 for(string x;std::getline(in,x,'\t');)args.push_back(x);
 std::cout<<attempt(args)<<std::endl;}
}
