#pragma once
#include "linux_ops.cuh"
#include "x86_process.cuh"
// An operation of an extern service is a function that makes the system call its C symbol stands
// for. It gets its arguments and its provider like any operation, and ignores the provider, which
// is 0: no layer can implement such a service. A symbol or type it does not know is an error of the
// operation, and so of the programs that call it.
// Where the C function and the system call differ: `zeros` arguments of 0 follow the written ones,
// and `extra` goes in at place `at` (End: after them, before the zeros).
enum{End=15,
 Usual,Code,  // -1 on failure, or the error code itself
 NullOnError,     // 0 on failure
 Terminal,Sleep,Random,Localtime, // isatty, usleep, getentropy, localtime_r
 Affinity,Config,Traced}; // sched_getaffinity, sysconf, ptrace
constexpr int Routine=1000; // from here on `number` is a routine of processCalls
struct SystemCall{int number=-1,zeros=0,at=-1,extra=0,result=Usual;};
// Out of line: inlined, its many returns add 900 bytes of spill code to external.
D __noinline__ SystemCall systemCall(Job&c,int x){
#define S(name,...) if(c.eq(x,name))return {__VA_ARGS__};
 S("read",0)S("write",1)S("open",2)S("close",3)S("stat",4)S("fstat",5)S("lstat",6)S("poll",7)S("lseek",8)S("mmap",9)S("mprotect",10)
 S("munmap",11)S("ioctl",16)S("pread",17)S("pwrite",18)S("writev",20)S("access",21)S("pipe",22)S("sched_yield",24)S("madvise",28)S("dup",32)
 S("dup2",33)S("alarm",37)S("getpid",39)S("sendfile",40)S("socket",41)S("connect",42)S("accept",43)S("sendto",44)S("recvfrom",45)
 S("sendmsg",46)S("recvmsg",47)S("shutdown",48)S("bind",49)S("listen",50)S("getsockname",51)S("getpeername",52)S("socketpair",53)
 S("setsockopt",54)S("getsockopt",55)S("fork",57)S("wait4",61)S("kill",62)S("uname",63)S("fcntl",72)S("flock",73)S("fsync",74)
 S("fdatasync",75)S("truncate",76)S("ftruncate",77)S("chdir",80)S("fchdir",81)S("rename",82)S("mkdir",83)S("rmdir",84)S("link",86)
 S("unlink",87)S("symlink",88)S("readlink",89)S("chmod",90)S("fchmod",91)S("umask",95)S("getrlimit",97)S("getrusage",98)
 S("getuid",102)S("getgid",104)S("geteuid",107)S("getegid",108)S("setpgid",109)S("getppid",110)S("setsid",112)S("getpgid",121)
 S("statfs",137)S("fstatfs",138)S("prctl",157)S("setrlimit",160)S("clock_gettime",228)S("clock_getres",229)S("_exit",231)
 S("epoll_wait",232)S("epoll_ctl",233)S("inotify_add_watch",254)S("inotify_rm_watch",255)S("openat",257)S("mkdirat",258)
 S("fstatat",262)S("unlinkat",263)S("renameat",264)S("linkat",265)S("symlinkat",266)S("readlinkat",267)S("utimensat",280)
 S("timerfd_create",283)S("timerfd_settime",286)S("accept4",288)S("eventfd",290)S("epoll_create1",291)S("dup3",292)S("pipe2",293)
 S("inotify_init1",294)S("getrandom",318)S("memfd_create",319)S("copy_file_range",326)S("faccessat",439)S("fchmodat",452)
 S("send",44,2)S("recv",45,2)S("waitpid",61,1)
 S("sigpending",127,0,End,8)S("sigtimedwait",128,0,End,8)S("signalfd",289,0,2,8) // 8: bytes of a signal set
 S("pthread_sigmask",14,0,End,8,Code)S("posix_fallocate",285,0,1,0,Code)S("posix_fadvise",221,0,-1,0,Code)S("futimens",280,1,1)
 S("select",23)S("nanosleep",35)S("waitid",247,1)S("sigprocmask",14,0,End,8)S("ppoll",271,0,End,8)S("getentropy",318,1,-1,0,Random)
 S("getcwd",79,0,-1,0,NullOnError)S("isatty",16,0,-1,0,Terminal)S("usleep",35,1,-1,0,Sleep)
 S("localtime_r",0,0,-1,0,Localtime)S("execve",59)
#define P(j,name) S("posix_spawn" name,Routine+j,0,-1,0,Code)
 P(0,"p")P(1,"_file_actions_init")P(2,"_file_actions_destroy")P(3,"_file_actions_addopen")P(4,"_file_actions_adddup2")
 P(5,"attr_init")P(6,"attr_destroy")P(7,"attr_setflags")P(8,"attr_setpgroup")P(9,"attr_setsigmask")P(10,"attr_setsigdefault")
#undef P
 S("sigaction",Routine+11)S("signal",Routine+12)S("raise",Routine+13)S("tcgetattr",Routine+14)S("tcsetattr",Routine+15)S("cfmakeraw",Routine+16)
 S("getifaddrs",Routine+17)S("freeifaddrs",Routine+18)S("execvpe",Routine+19)S("execv",Routine+20)S("getloadavg",Routine+21)
 S("getaddrinfo",Routine+22,0,-1,0,Code)S("freeaddrinfo",Routine+23)
  S("pthread_create",Routine+24,0,-1,0,Code)S("pthread_join",Routine+25,0,-1,0,Code)S("pthread_kill",Routine+26,0,-1,0,Code)S("ptrace",101,0,-1,0,Traced)
 S("tcflush",16,0,1,0x540B)
 S("sched_getaffinity",204,0,-1,0,Affinity)S("sysconf",0,0,-1,0,Config)
#undef S
 return {};}
// The size and alignment of a type in C, or -1.
D __noinline__ int Lower::sizeC(int ty,int&align,int level){
 if(ty==Bool)return align=1;
 if(integer(ty)||floating(ty))return align=widthOf(ty);
 if(level>4)return -1;
 int span=self&&self->end>self->begin?self->end-self->begin:0;
 if(span>(1<<24))span=1<<24;
 if(++typeSteps>65536+16*span){fail(8,self->name);return -1;}
 // Per-function open-addressed cache in the top of h->pc (disjoint from pc[0..192) scratch).
 // Probes until match or empty, never evicts, stops inserting at 3/4 full so verdicts depend
 // only on program order, never on type ID scheduling.
 if(!sizeCacheCap&&h&&h->pc&&h->ops>=320){
  int cap=h->ops>=1024?256:(h->ops>=512?128:64);
  int*tab=h->pc+h->ops-2*cap;
  for(int q=0;q<2*cap;q+=2)tab[q]=0;
  sizeCacheCap=(short)cap;sizeCacheUsed=0;}
 int*tab=sizeCacheCap?h->pc+h->ops-2*sizeCacheCap:nullptr;
 unsigned mask=(unsigned)sizeCacheCap-1;
 if(tab){
  unsigned idx=((unsigned)ty*2654435761u)&mask;
  for(int probe=0;probe<sizeCacheCap;probe++,idx=(idx+1)&mask){
   int key=tab[2*idx];
   if(!key)break;
   if((key>>2)==ty){align=1<<(key&3);return tab[2*idx+1];}}}
 int res=-1;
 if(types.kind(ty)==ArrayOf){
  int one=sizeC(types.a(ty),align,level+1);if(one<0)return -1;
  U total=(U)one*(U)types.b(ty);
  if(total>0x7fffffffULL)return -1;
  res=(int)total;
 }else{
  int args[MaxFields]={},decl=nominal(ty,args);
  if(decl<0||d[decl].tag!=Struct||!(d[decl].flags&(LikeC|Bare))||d[decl].fieldAttributes||!(align=declaredAlign(*this,decl)))return -1;
  U size=0;
  int prevTy=0,prevSize=0,prevAlign=1;
  for(int j=0;j<d[decl].count;j++){
   int ft=types.subst(d[decl].types[j],args),own=1,one;
   if(j>0&&ft==prevTy){own=prevAlign;one=prevSize;}
   else{one=sizeC(ft,own,level+1);if(one<0)return -1;prevTy=ft;prevSize=one;prevAlign=own;}
   size=(size+(U)own-1)/(U)own*(U)own+(U)one;
   if(size>0x7fffffffULL)return -1;
   if(own>align)align=own;}
  size=(size+(U)align-1)/(U)align*(U)align;
  if(size>0x7fffffffULL)return -1;
  res=(int)size;}
 if(tab&&align<=8&&sizeCacheUsed*4<sizeCacheCap*3){
  unsigned idx=((unsigned)ty*2654435761u)&mask;
  for(int probe=0;probe<sizeCacheCap;probe++,idx=(idx+1)&mask){
   int key=tab[2*idx];
   if(!key){tab[2*idx]=(ty<<2)|(__ffs(align)-1);tab[2*idx+1]=res;sizeCacheUsed++;break;}
   if((key>>2)==ty)break;}}
 return res;}
// Copies the record in local `record` to the C struct in local `memory`, or back.
D __noinline__ void Lower::copyC(int record,int memory,int ty,int at,bool back,int x,int rows,int stride){
 int args[MaxFields]={},decl=nominal(ty,args);
 if(decl<0||r->error)return;
 Decl&e=d[decl];
 for(int j=0,run=1;j<e.count&&!r->error;j+=run){
 int part=types.subst(e.types[j],args),align=1,size=sizeC(part,align),word=j,from=record;run=1;
 if(size<0){if(!r->error)fail(5,x);return;}
 U off=((U)at+(U)align-1)/(U)align*(U)align;
 if(off+(U)size>0x7fffffffULL){fail(8,x);return;}
 at=(int)off;
 bool list=types.kind(part)==ArrayOf;
 int one=list?types.a(part):part,count=list?types.b(part):1;
 if(size>0){
 bool plain=one==Bool||integer(one)||floating(one);
 if(!plain||list){
 if(rows){fail(5,x);return;}
 from=bind(-1,part);emit(Load,record);emit(Field,j);emit(Store,from);word=0;}
 if(!plain)copyC(from,memory,one,at,back,x,list?count:0,list?size/count:0);
 else{
 if(!list)while(j+run<e.count&&types.subst(e.types[j+run],args)==part){run++;size+=align;}
 CopyC c{__ffs(align)-1,word,list?count:run,at,rows,stride,integer(one)&&isSigned(one),back};
 if(!c.fits()){fail(8,x);return;}
 emit(Load,from);emit(Load,memory);emit(RtOp,RtCopyC,c.bits());emit(Drop);}}
 at+=size;}}
// The word of the record that a handle consists of, or -1: C gets the handle as this word.
D int Lower::handleWord(int ty){
 int args[MaxFields]={},decl=nominal(ty,args);if(decl<0)return -1;
 Decl&e=d[decl];
 if(e.tag==Struct&&e.flags&Bare&&e.count==1&&integer(types.subst(e.types[0],args)))return 0;
 return e.tag==Enum&&e.count==1&&(eq(e.name,"CStr")||eq(e.name,"CStrPtr"))&&e.width(0)==1?1:-1;} // after the variant
// Calls a job of rt_job_parts. A trap in it ends the program, as in Blood outside of a library.
D __noinline__ void Lower::runJob(int x){
 if(!keeps()||self->count!=2||self->types[0]!=U64||self->types[1]!=U64||self->ret!=Unit||self->muts||self->fails){fail(5,x);return;}
 // Generated code addresses are positive. A complemented address selects
 // the packet adapter. Never read a third word from this 16-byte payload.
 load(0);emit(Push);emit('<',I64);int inlineJob=emit(Zero);
 load(1);load(0);emit('~',U64);emit(Dispatch,1);int done=emit(Jump);patch(inlineJob);
 load(0);load(1);int none=emit(Zero);load(1);emit(Field,1);int end=emit(Jump);patch(none);emit(Push);patch(end);
 // The job can store what it made in a local of its parent, which the signature of this call does
 // not show. So what it leaves on the heap stays.
 int job=bind(-1,U64);emit(Pack,2);emit(Store,job);emit(Load,job);emit(CallSlot,1,0);emit(Drop);emit(Load,job);emit(MemOp,MemSettle);patch(done);}
constexpr U ErrnoWord=1; // of MemTlsAddr: the word before it, the last state slot, which std.rt.STATE_* leaves free
// Whether this operation of an extern service, or the service, is for other systems only. Then every
// call of it stands behind a test of the system.
D __noinline__ bool elsewhere(Lower&l){
 for(int j=l.self->name-1,level=0;level<2;level++,j=l.heads[l.self->owner]){
 while(l.eq(j-1,W("pub"))||l.eq(j-1,W("priv"))||l.eq(j-1,"extern")||l.eq(j-1,"shareable"))j--;
 for(int p=attributesFrom(l,j);p+2<j;p++)
 if(l.k(p)=='@'&&l.eq(p+1,"target")&&l.k(p+2)=='('){
 bool linux_=false;for(int q=p+3;q<l.t[p+2].mate;q++)linux_|=l.eq(q,"linux");
 if(!linux_)return true;}}
 return false;}
// Pushes a CFn: the address of code with which C can call the function marked @c_fn("n"), name being n.
// The operations of std that ask for one are compiled once, when std is loaded.
// all: in the library too.
D __noinline__ int exported(Lower&l,int name,bool all=false){
 for(int j=all||l.keeps()?0:l.base;j<l.r->nf;j++){
 Decl&e=l.d[j];
 if(e.tag!=Fn||e.intrinsic||e.generics)continue;
 int at=e.name-1;while(l.k(at)=='.')at-=2;
 while(l.eq(at-1,W("pub"))||l.eq(at-1,W("priv")))at--;
 for(int p=attributesFrom(l,at);p+3<at;p++)
 if(l.k(p)=='@'&&(l.eq(p+1,"c_fn")||l.eq(p+1,"export"))&&l.k(p+2)=='('&&l.same(p+4,name))return j;}
 return -1;}
// Whether a service is an extern one, whose provider is 0. A request has no heads[] for the items of the library, but
// an operation follows its service, and only that of an extern service has a C name.
D bool externService(Lower&l,int service){
 if(service>=l.base)return isExtern(l,service);
 const Decl&e=l.d[service+1];return service+1<l.base&&e.tag==Sig&&e.owner==service&&e.intrinsic;}
// An operation whose C name is that of a Blood function, `@c_fn("n") fn f(..)`, calls f. As blood_term_wake, which
// std defines and the terminal package binds. False if there is none, or if the two do not agree word for word.
D __noinline__ bool exportedCall(Lower&l,int x){
 int found=l.k(x)==Text?exported(l,x,true):-1;if(found<0)return false;
 Decl&f=*l.self,&e=l.d[found];
 if(f.fails||e.fails||f.count!=e.count||f.ret!=e.ret||f.muts||e.muts||f.moves||e.moves)return false;
 if(f.ret!=Unit&&f.ret!=Bool&&!integer(f.ret))return false;
 for(int j=0;j<f.count;j++)if(f.types[j]!=e.types[j]||(f.types[j]!=Bool&&!integer(f.types[j])))return false;
 for(int j=0;j<e.needs;j++)if(!externService(l,e.need[j]))return false;
 for(int j=0;j<f.count;j++)l.putLoad(j);
 for(int j=0;j<e.needs;j++)l.put(Push);
 l.put(Invoke,found,e.count+e.needs);return true;}
D __noinline__ void Lower::callback(int name){
 int found=exported(*this,name);
 if(found<0){fail(5,name);return;}
 Decl&e=d[found];
 bool plain=e.count<=6&&!e.fails&&!e.muts&&(e.ret==Unit||e.ret==I32||e.ret==U64);
 for(int j=0;j<e.count;j++)plain&=e.types[j]==I32||e.types[j]==U32||e.types[j]==U64;
 for(int j=0;j<e.needs;j++)plain&=externService(*this,e.need[j]);
 if(!plain){fail(5,name);return;}
 emit(RtOp,RtCBack,8);
 int skip=emit(Jump),entry=emit(RtOp,RtCBack,6);
 for(int j=0;j<e.count;j++){emit(RtOp,RtCBack,j);if(e.types[j]!=U64)emit(Narrow,e.types[j]);}
 for(int j=0;j<e.needs;j++)emit(Push);
 emit(Invoke,found,e.count+e.needs);emit(RtOp,RtCBack,7);
 patch(skip);emit(CodeAddr,entry);emit(Pack,1);}
// More than the heap can ever hold, see the start in x86.cuh. C answers that there is no memory; so does
// glibc for what the system cannot map. std.rt.rt_alloc stops the program instead, see runtimeBody().
constexpr U MaxBlock=16ull<<30;
// realloc and calloc for std, as in glibc. 0 is its answer for a length that overflows or is above
// MaxBlock, which leaves the old block as it is, and for a block resized to nothing.
D __noinline__ bool resized(Lower&l,int x){
 bool zeroed=l.eq(x,"calloc");
 if(!zeroed&&!l.eq(x,"realloc"))return false;
 if(!l.keeps()||l.self->count!=2||l.self->types[0]!=U64||l.self->types[1]!=U64||l.self->ret!=U64||l.self->muts||l.self->fails){l.fail(5,x);return true;}
 int size=l.bind(-1,U64),to=l.bind(-1,U64),end=-1;
 if(zeroed){
 l.putLoad(0);int none=l.put(Zero);
 l.put(Push,0,MaxBlock);l.putLoad(0);l.put('/',U64);l.putLoad(1);l.put('<',U64);int fits=l.put(Zero);
 l.put(Push);end=l.put(Jump,end);l.patch(none);l.patch(fits);
 l.putLoad(0);l.putLoad(1);l.put('*',U64);l.put(Store,size);
 cBlock(l,size,to);
 // as a slice of words, by its address
 l.put(Load,to);l.put(Load,size);l.put(Push,0,7);l.put('+',U64);l.put(Push,0,8);l.put('/',U64);l.put(Pack,2);
 l.put(Push,0,8);l.put('+',U64);l.put(Pack,1);l.put(Push,0,8);l.put('+',U64);l.put(ByteOp,ByteZero);l.put(Drop);}
 else{
 l.putLoad(1);l.put(Store,size);
 l.put(Push,0,MaxBlock);l.putLoad(1);l.put('<',U64);int fits=l.put(Zero);l.put(Push);end=l.put(Jump,end);l.patch(fits);
 l.putLoad(0);int null=l.put(Zero);l.putLoad(1);int nothing=l.put(Zero);
 l.putLoad(0);l.put(Push,0,16);l.put('-',U64);l.put(Push);l.put(MemOp,MemLoadU64);l.putLoad(0);l.put(Push,0,BlockMark);l.put('^',U64);l.put(Eq,U64);
 int foreign=l.put(Zero),some=l.put(Jump);l.patch(foreign);l.put(Push);l.put(Push);l.put(MemOp,MemTrap);l.put(Drop);int stopped=l.put(Jump);
 l.patch(nothing);l.put(Push);end=l.put(Jump,end);l.patch(null);l.patch(some);l.patch(stopped);
 cBlock(l,size,to);
 l.putLoad(0);int fresh=l.put(Zero);
 auto old=[&]{l.putLoad(0);l.put(Push,0,8);l.put('-',U64);l.put(Push);l.put(MemOp,MemLoadU64);};
 old();l.put(Load,size);l.put('<',U64);int shorter=l.put(Zero);old();l.put(Store,size);l.patch(shorter);
 l.put(Load,to);l.put(Push);l.putLoad(0);l.put(Push);l.put(Load,size);l.put(MemOp,MemCopy);l.put(Drop);l.patch(fresh);}
 l.put(Load,to);l.patchChain(end);return true;}
// What C and Blood can hand each other, as Blood's check has it. `--check` asks this for the operations
// of the package, whose C functions nothing here links. A build still refuses each unknown symbol.
// Nothing but a machine word crosses for a function, so a parameter `f: fn(A) -> B` and a std.ffi.CFn of
// that type ask functionC the same question.
enum{Handles=1,Refines=2}; // what a flat value may hold: C must not write over either, nor return the second
D bool scalarC(int ty){return ty==Bool||integer(ty)||floating(ty);}
// The integer that holds the tag of an enum with @repr(u8) or @repr(C, u8), or 0.
D __noinline__ int tagOfC(Lower&l,int decl){
 int j=layoutKeyword(l,decl),tag=0;if(j<0)return 0;
 while(l.eq(j-1,W("pub"))||l.eq(j-1,W("priv"))||l.eq(j-1,W("linear")))j--;
 for(int p=attributesFrom(l,j);p+3<j;p++){
 if(l.k(p)!='@'||l.k(p+2)!='(')continue;
 if(l.eq(p+1,"align"))return 0;
 if(l.eq(p+1,"repr")){int q=p+3;if(l.eq(q,"C")&&l.k(q+1)==',')q+=2;tag=scalarName(l.s+l.t[q].pos,l.t[q].len);}}
 return integer(tag)?tag:0;}
D __noinline__ bool flatC(Lower&l,int ty,int may,int level);
D __noinline__ bool functionC(Lower&l,int fn,int level);
D bool sizeTypeC(Lower&l,int ty){return ty>=Named&&ty<Open&&l.d[ty-Named].space==StdFfiSpace&&l.eq(l.d[ty-Named].name,"CSize");}
// The type argument of Ptr<T>, MutPtr<T> or CFn<T>, or 0.
D int aimC(Lower&l,int ty){return l.types.kind(ty)==Instance?l.types.a(l.types.b(ty)):0;}
// A pointer that Blood keeps from being made up: a field that is priv, or a pointer type of std.ffi.
// 2 for a linear one, which C may be lent, and which only a function that C calls may take or return.
D __noinline__ int handleC(Lower&l,int ty,int level){
 int decl=l.nominal(ty);if(decl<0)return 0;
 Decl&e=l.d[decl];
 if(e.space==StdFfiSpace){
 if(l.eq(e.name,"CStr"))return 1;
 int to=aimC(l,ty);
 if(l.eq(e.name,"CFn"))return l.types.kind(to)==BareFnOf?functionC(l,to,level+1):to&&scalarC(to);
 return (l.eq(e.name,"Ptr")||l.eq(e.name,"MutPtr"))&&!sizeTypeC(l,to)&&flatC(l,to,Handles,level+1);}
 return e.tag==Struct&&e.flags&Bare&&!e.generics&&e.count==1&&e.privs&1&&e.types[0]==U64?e.flags&Linear?2:1:0;}
// A struct with a layout of C, or an enum with one whose variants carry values.
D bool recordC(Lower&l,int ty){
 int decl=ty>=Named&&ty<Open?ty-Named:-1;
 return decl>=0&&!(l.d[decl].flags&Linear)&&!l.d[decl].generics&&l.d[decl].flags&(LikeC|Bare)&&
 (l.d[decl].tag==Struct?l.d[decl].count>0:l.d[decl].tag==Enum&&l.d[decl].arity&&tagOfC(l,decl));}
D bool refinedC(Lower&l,int ty){return ty>=Named&&ty<Open&&l.d[ty-Named].tag==Refined&&scalarC(l.under(ty));}
D bool enumC(Lower&l,int ty){return ty>=Named&&ty<Open&&l.d[ty-Named].tag==Enum&&!l.d[ty-Named].arity&&tagOfC(l,ty-Named);}
// Whether memory of this type means the same to C.
D __noinline__ bool flatC(Lower&l,int ty,int may,int level){
 if(scalarC(ty))return true;
 if(level>8||stackLow(l.top))return false;
 int span=l.self->end-l.self->begin;
 if(++l.typeSteps>65536+16*min(max(span,0),1<<24)){l.fail(8,l.self->name);return false;}
 if(l.types.kind(ty)==ArrayOf)return flatC(l,l.types.a(ty),may,level+1);
 if(l.types.kind(ty)==SimdOf){int part=l.types.a(ty),lanes=l.types.b(ty);return part!=Bool&&scalarC(part)&&lanes>1&&lanes*widthOf(part)<=16;}
 if(refinedC(l,ty))return may&Refines;
 if(int handle=handleC(l,ty,level))return handle==1&&may&Handles;
 if(enumC(l,ty))return true;
 if(!recordC(l,ty))return false;
 Decl&e=l.d[ty-Named];
 if(e.tag==Struct){for(int j=0;j<e.count;j++)if((!j||e.types[j]!=e.types[j-1])&&!flatC(l,e.types[j],may,level+1))return false;}
 else for(int v=0;v<e.count;v++)for(int j=0;j<e.width(v);j++)if(!flatC(l,e.params[e.types[v]+j],may,level+1))return false;
 return true;}
// called: C calls this function, which is Blood's. Then a linear handle may move either way.
D __noinline__ bool resultC(Lower&l,int ty,bool called=false,int level=0){
 if(ty==Unit||scalarC(ty)||enumC(l,ty))return true;
 bool option=l.types.kind(ty)==OptionOf;
 if(int handle=handleC(l,option?l.types.a(ty):ty,level))return handle==1||called;
 return !option&&recordC(l,ty)&&flatC(l,ty,Handles,level);}
// A parameter. mode is a kind of Cons, pointer stands for @ptr, and tail for a place after `...`.
D __noinline__ bool argumentC(Lower&l,int ty,int mode,bool pointer,bool tail,int level=0){
 bool mut=mode==ConsMut,move=mode==ConsMove;int may=mut?0:move?Handles:Handles|Refines,kind=l.types.kind(ty);
 if(kind==OptionOf){
 int in=l.types.a(ty);
 if(pointer)return !move&&!tail&&l.types.isSlice(in)&&!(mut&&l.types.a(in)==Bool)&&flatC(l,l.types.a(in),may,level);
 if(int handle=handleC(l,in,level))return handle==1||(!mut&&!move);
 return !move&&!sizeTypeC(l,in)&&recordC(l,in)&&flatC(l,in,may,level);}
 if(kind==SliceOf)return !move&&!tail&&flatC(l,l.types.a(ty),may,level);
 if(pointer||(tail&&move))return false;
 if(int handle=handleC(l,ty,level))return handle==1||(!mut&&!move);
 if(tail&&!mut){ // C promotes what is narrower, so only what it passes as it is
 int as=refinedC(l,ty)?l.under(ty):enumC(l,ty)?tagOfC(l,ty-Named):ty;
 if(scalarC(as))return as==F64||(integer(as)&&widthOf(as)>=4);
 if(recordC(l,ty)&&l.d[ty-Named].flags&Bare)return sizeTypeC(l,ty);}
 if(scalarC(ty)||enumC(l,ty))return !move;
 if(refinedC(l,ty))return !mut&&!move;
 return recordC(l,ty)&&flatC(l,ty,may,level);}
// Whether C can call a function of this type. Its parameters come from C, so none is refined.
D __noinline__ bool functionC(Lower&l,int fn,int level){
 if(level>8||stackLow(l.top)||!resultC(l,l.types.b(fn),true,level))return false;
 for(int list=l.types.a(fn);list;list=l.types.b(list)){
 int in=l.types.a(list),how=l.types.kind(list);
 if(how==ConsMove){if(handleC(l,in,level)==2)continue;return false;}
 if(refinedC(l,in)||(how==Cons&&recordC(l,in)&&!flatC(l,in,Handles,level))||!argumentC(l,in,how,false,false,level))return false;}
 return true;}
// The quoted name in `@c_symbol("name") fn f()`, or 0.
D int symbolC(Lower&l){
 int q=l.self->name-2;if(l.eq(q,"priv")||l.eq(q,"pub"))q--;
 return l.self->intrinsic==l.self->name&&l.k(q)==')'&&l.eq(l.t[q].mate-1,"c_symbol")?l.t[q].mate+2:0;}
// Whether such an operation gives an address of the type it says. Where a function of this package has
// the name, that is its own type. Any other name is for the linker of Blood, so only a check accepts it.
D __noinline__ bool addressC(Lower&l,int name){
 Decl&f=*l.self;int decl=l.nominal(f.ret);
 if(f.count||f.fails||decl<0||l.d[decl].space!=StdFfiSpace||handleC(l,f.ret,0)!=1)return false;
 if(l.eq(l.d[decl].name,"Ptr"))return true;
 if(!l.eq(l.d[decl].name,"CFn"))return false;
 int found=exported(l,name);if(found<0)return true;
 Decl&e=l.d[found];int list=0;
 for(int j=e.count-1;j>=0;j--)list=l.types.make(e.muts>>j&1?ConsMut:e.moves>>j&1?ConsMove:Cons,e.types[j],list);
 return !e.fails&&aimC(l,f.ret)==l.types.make(BareFnOf,list,e.ret);}
// Whether the signature of this operation crosses to C.
D __noinline__ bool signatureC(Lower&l){
 Decl&f=*l.self;bool tail=false;
 for(int j=0;j<f.count;j++){
 int ty=f.types[j],q=f.fields[j]-1,mode=f.muts>>j&1?ConsMut:f.moves>>j&1?ConsMove:Cons;
 if(mode!=Cons)q--;
 bool pointer=l.eq(q,"ptr")&&l.k(q-1)=='@';if(pointer)q-=2;
 if(l.k(q)==Dots){if(!j)return false;tail=true;}
 if(f.views>>j&1)return false;
 if(l.types.isFn(ty)){ // a function for C to call
 if(mode!=Cons||pointer||tail||!functionC(l,ty,0))return false;}
 else if(!argumentC(l,ty,mode,pointer,tail))return false;}
 if(f.fails){ // one record of one i32, for errno
 int error=l.types.a(f.fails),decl=l.nominal(error);
 return !l.types.b(f.fails)&&decl>=0&&l.d[decl].tag==Struct&&l.d[decl].count==1&&l.d[decl].types[0]==I32&&(f.ret==I32||f.ret==I64);}
 return f.views>>ViewHeld?false:resultC(l,f.ret);}
#include "lower_clink.cuh"
// C gets the address of code only. So a function for it is a declared one, or a closure on its own.
// Neither may use a service, which a closure captures like any name around it. The check of Blood lets
// a function for `|A| -> B` do both. No C could call that, so a build refuses it.
D __noinline__ void Lower::forC(int j,int ty){
 if(r->error)return;
 int x=node(j).pos,dest;bool bare=types.kind(ty)==BareFnOf||r->entry!=CheckPackage;
 if(node(j).op==Closure?captures&&bare:node(j).op!=Var||seek(x)>=0||(dest=find(x))<0||d[dest].tag!=Fn||(bare&&d[dest].needs))fail(4,x);
 // C gets the address of code instead of a function value.
 if(r->error||keeps()||r->entry==CheckPackage||!cLinked.slot)return;
 if(node(j).op==Closure)fail(5,x);else callbackC(*this,dest,x);}
D __noinline__ void Lower::external(){
 constexpr int Scalar=1,Bytes=2,Record=3,Handle=4;
 int x=self->intrinsic,n=0,memory[MaxFields],kind[MaxFields];
 // Never dispatch a non-Linux operation by its C symbol, even for a known syscall.
 if(self->flags&OtherTarget){put(Push);put(Push);put(MemOp,MemTrap);return;}
 if(r->entry==CheckPackage&&!keeps()&&k(x)==Text&&signatureC(*this)){put(Push);put(Push);put(MemOp,MemTrap);return;}
 if(r->error)return;
 if(!keeps())if(int name=symbolC(*this)){
 if(!addressC(*this,name)){fail(5,x);return;}
 if(r->entry==CheckPackage){put(Push);put(Push);put(MemOp,MemTrap);}
 else if(eq(d[nominal(self->ret)].name,"CFn"))callback(name);
 else fail(5,name);
 return;}
 if(!keeps()&&k(x)==Text)if(U address=linkedC(*this,x)){callC(*this,address,x);return;}
 if(k(x)==Text&&eq(x,"getenv")){
 // EnvRawSys returns the original process bytes. Decoding and validation
 // belong to std.ffi.CStr.to_str, not the lookup.
 int key=self->count==1?nominal(self->types[0]):-1;
 int raw=types.kind(self->ret)==OptionOf?nominal(types.a(self->ret)):-1;
 if(!keeps()||self->muts||self->fails||key<0||raw<0||
    d[key].space!=StdSpace||!eq(d[key].name,"EnvKeyPtr")||
    handleWord(self->types[0])!=0||d[key].types[0]!=U64||
    d[raw].space!=StdFfiSpace||handleWord(types.a(self->ret))!=1||
    d[raw].params[0]!=U64){fail(5,x);return;}
 int ptr=bind(-1,U64);
 putLoad(0);put(Field,0);put(LinuxOp,LinuxGetenv);put(Store,ptr);
 put(Load,ptr);int missing=put(Zero);
 put(Push,0,1);put(Push);put(Load,ptr);put(Pack,2);put(Pack,2);
 int end=put(Jump);patch(missing);put(Push);put(Pack,1);patch(end);return;}
 if(k(x)==Text&&eq(x,"blood_arg")){ // std.os.Argv.get: an argument after the program's name
  if(!keeps()||self->count!=1||self->types[0]!=U64||self->muts||self->fails||
     types.kind(self->ret)!=OptionOf||types.a(self->ret)!=Str){fail(5,x);return;}
  // std.rt.arg_at replaces bytes that are no UTF-8. This item is compiled once, when std is loaded.
  for(int j=0;j<r->nf;j++){
  Decl&e=d[j];
  if(e.tag==Fn&&e.space==StdRuntimeSpace&&e.count==1&&e.types[0]==U64&&e.ret==self->ret&&!e.fails&&!e.needs&&eq(e.name,"arg_at")){
  putLoad(0);put(Invoke,j,1);return;}}
  fail(5,x);return;}
 if(k(x)==Text&&eq(x,"__errno_location")){
  int to=types.kind(self->ret)==OptionOf?types.a(self->ret):0;
  if(!keeps()||self->count||self->fails||!to||handleWord(to)!=0){fail(5,x);return;}
  put(Push,0,1);put(MemOp,MemTlsAddr,ErrnoWord);put(Pack,1);put(Pack,2);return;}
 // There is no dynamic linker, so no optional symbol or library is found, and there is no error to
 // tell. Nothing runs at the exit of a thread or in a forked child either. Only the lock
 // diagnostics of std ask for that, and they go on without it when these fail.
 if(k(x)==Text&&keeps()&&!self->fails){
  int answer=eq(x,"dlsym")||eq(x,"dlopen")||eq(x,"dlerror")||eq(x,"dlclose")?0:eq(x,"pthread_key_create")?11:eq(x,"pthread_setspecific")?22:eq(x,"pthread_atfork")?12:-1;
  if(answer>=0&&(self->ret==U64||self->ret==I32)){put(Push,0,answer);return;}}
 // So nothing can have been kept under a key either.
 if(k(x)==Text&&keeps()&&eq(x,"pthread_getspecific")&&self->count==1&&self->types[0]==U32&&types.kind(self->ret)==OptionOf&&!self->muts&&!self->fails){put(Push);put(Pack,1);return;}
 // A thread is known by the address of its block.
 if(k(x)==Text&&eq(x,"pthread_self")&&!self->count&&self->ret==U64&&!self->fails){put(MemOp,MemTlsAddr);return;}
 if(x==self->name&&keeps()&&self->space==StdRuntimeSpace&&!self->count&&!self->fails&&handleWord(self->ret)==0&&
    k(x-2)==')'&&eq(t[x-2].mate-1,"c_symbol")){
  // Null, for a hook that is never called: the profile is off (runtimeBody), and pthread_key_create and
  // pthread_atfork above turn the other two down. A signal handler must not be null, so the rest is refused.
  int name=t[x-2].mate+2; // after the bracket and the quote
  if(eq(name,"blood_rt_profile_exit")||eq(name,"blood_rt_lockdep_tls_dtor")||eq(name,"blood_rt_lockdep_atfork_child")){
   put(Push);put(Pack,1);return;}}
 // The address of a function of std that C calls, such as a signal handler: @c_symbol("n") of @c_fn("n").
 // One for another system is a trap below, as its other operations are.
 if(x==self->name&&keeps()&&!self->count&&!self->fails&&handleWord(self->ret)==0&&k(x-2)==')'&&eq(t[x-2].mate-1,"c_symbol")&&!elsewhere(*this)){
  callback(t[x-2].mate+2);return;}
 if(k(x)==Text&&eq(x,"strlen")){ // the length word of a copy
  int word=self->count==1?handleWord(self->types[0]):-1;
  if(!keeps()||word<0||self->ret!=U64||self->muts||self->fails){fail(5,x);return;}
  putLoad(0);put(Field,word);put(RtOp,RtStrFromCstr);put(LoadInd);return;}
 if(k(x)==Text&&eq(x,"getpagesize")){
  if(self->count||self->ret!=I32||self->fails){fail(5,x);return;}
  put(Push,0,4096);return;}
 if(k(x)==Text&&eq(x,"posix_memalign")){
  if(self->count!=3||self->types[0]!=U64||self->types[1]!=U64||self->types[2]!=U64||self->muts!=1||self->ret!=I32||self->fails){fail(5,x);return;}
  // EINVAL unless the alignment is a power of two and holds a pointer.
  putLoad(1);put(Push,0,8);put('<',U64);int large=put(Zero);put(Push,0,22);int small=put(Jump);patch(large);
  putLoad(1);putLoad(1);put(Push,0,1);put('-',U64);put('&',U64);int power=put(Zero);put(Push,0,22);int other=put(Jump);patch(power);
  int own=keeps()?BlockHead:0,full=-1;
  if(own){put(Push,0,MaxBlock);putLoad(1);putLoad(2);put('|',U64);put('<',U64);int fits=put(Zero);put(Push,0,12);full=put(Jump);patch(fits);} // ENOMEM
  put(Load,0);putLoad(2);putLoad(1);put('+',U64);if(own){put(Push,0,own);put('+',U64);}
  put(MemOp,MemAlloc);putLoad(1);put('+',U64);put(Push,0,own?own-1:1);put(own?'+':'-',U64);
  put(Push);putLoad(1);put(Num::Intrinsic,U64,Num::WrapSub);put('&',U64);put(StoreInd,U64);
  if(own){int to=bind(-1,U64),size=bind(-1,U64);putLoad(0);put(Store,to);putLoad(2);put(Store,size);cBlock(*this,size,to,true);}
  put(Push);patch(small);patch(other);if(full>=0)patch(full);return;}
 if(k(x)==Text&&eq(x,"blood_rt_run_job")){runJob(x);return;}
 if(k(x)==Text&&resized(*this,x))return;
 if(k(x)==Text&&eq(x,"getauxval")){
 if(self->count!=1||self->types[0]!=U64||self->ret!=U64||self->muts||self->fails){fail(5,x);return;}
 putLoad(0);put(RtOp,RtAuxValue);return;}
 bool any=k(x)==Text&&eq(x,"syscall"); // its first argument is the number
 SystemCall call;
 // `@indirect fn f(address: u64, ..)` calls the C function at the address.
 int mark=x-2;if(eq(mark,"priv")||eq(mark,"pub"))mark--;
 bool indirect=x==self->name&&eq(mark,"indirect")&&k(mark-1)=='@';
 if(indirect){
 if(!self->count||self->types[0]!=U64||self->fails||(self->ret!=U64&&self->ret!=I64&&self->ret!=U32&&self->ret!=I32&&self->ret!=Unit)){fail(5,x);return;}
 any=true;}
 else if(!any){if(k(x)==Text)call=systemCall(*this,x);
 // std's own threads share the state of the process, which is not ready for a second one.
 if(keeps()&&call.number>=Routine+24&&call.number<=Routine+26)call.number=-1;
 if(call.number<0){
 if(callC(*this,0,x))return;
 if(!keeps()||!elsewhere(*this)){fail(5,x);return;}
 put(Push);put(Push);put(MemOp,MemTrap);return;}
 // These list only what std reads: the flags and the address of each interface.
 if((call.number==Routine+17||call.number==Routine+18)&&!keeps()){fail(5,x);return;}}
 else if(!self->count||self->types[0]!=I64){fail(5,x);return;}
 if(call.number==Routine+24)atomicOr(&r->shared->features,StartsThreads);
 // Of a list of texts: 0 for a slice, 1 for a Vec, whose only field is the list, else -1.
 auto textList=[&](int ty){return types.isSlice(ty)&&types.a(ty)==Str?0:vecElement(*this,ty)==Str?1:-1;};
 auto extra=[&]{put(Push,0,call.extra);n++;};
 // ptrace(request, pid, address, data) -> a word. For the requests 1 to 3 the kernel writes the word it
 // read to the address in data, while C returns it. So it gets memory of its own there.
 int peek=-1,seen=-1;
 if(call.result==Traced){
 if(self->count!=4||self->muts||self->types[0]!=I32||self->types[1]!=I32||self->types[2]!=U64||self->types[3]!=U64||self->ret!=I64){fail(5,x);return;}
 peek=bind(-1,U64);seen=bind(-1,U64);put(Push);putLoad(0);put('<',U64);putLoad(0);put(Push,0,4);put('<',U64);put('&',U64);put(Store,peek);
 put(Push,0,8);put(MemOp,MemAlloc);put(Store,seen);}
 // The kernel is done with the memory of a plain system call when it returns. So what this body makes for the
 // arguments is released after the copies back, like a pass of a loop: enclose() keeps it if one of them
 // stores an address in older memory. C code and the routines may keep an address, so theirs stays. So may some
 // system calls: keptCall() raises the floor for those, and localtime_r returns one. What a signal handler makes during
 // the call is out of reach here: it has a heap of its own, see BackHeap.
 const bool brief=!indirect&&(any||call.number<Routine)&&(call.result!=Localtime||keeps());int stood=-1;
 auto made=[&]{put(MemOp,MemAlloc,brief);};
 // C memory of its own for an argument that crosses as a pointer.
 auto room=[&](int size){int id=bind(-1,U64);put(Push,0,size);made();put(Store,id);return id;};
 // A NUL inside a path or word is EINVAL where the operation can fail, and a trap in RtPath elsewhere.
 if(keeps()&&self->fails)for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j],at=0,top=0,end=0;int texts=textList(ty);bool list=texts>=0;auto all=[&]{putLoad(j);if(texts)put(Field,0);};
 if((ty!=Str&&!list)||self->muts>>j&1)continue;
 if(list){at=bind(-1,U64);put(Push);put(Store,at);top=h->no;put(Load,at);all();put(BufOp,BufLen);put('<',U64);end=put(Zero);}
 if(list){all();put(Load,at);put(BufOp,BufGet);}else putLoad(j);
 put(RtOp,RtPath,1);int nul=put(Zero),fine=put(Jump);patch(nul);
 put(Push,0,22);put(Pack,1);wrap(types.a(self->fails),x);patch(fine);
 if(list){put(Load,at);put(Push,0,1);put('+',U64);put(Store,at);put(Jump,top);patch(end);}}
 if(brief)stood=heapMark();
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j],align=1,size;bool mut=self->muts>>j&1;kind[j]=0;
 // C reads no str and no view, but std has its own rule: it passes str for a path. Only a handle
 // may be moved here. Blood passes a moved record by value, which is not done yet.
 if((!keeps()&&(ty==Str||self->views>>j&1))||(self->moves>>j&1&&handleWord(ty)<0)){fail(5,self->fields[j]);return;}
 if(j==call.at)extra();
 if(types.isSlice(ty)&&types.a(ty)==Byte){ // pointer and size, or with @ptr the pointer. A slice keeps a word per byte
 int q=self->fields[j]-1;if(eq(q,"mut"))q--;
 int all=memory[j]=bind(-1,U64);putLoad(j);put(Dup);put(BufOp,BufLen);put(BufOp,BufIntoStr);put(Push,0,8);put('+',U64);
 put(Store,all);put(Load,all);n++;if(mut)kind[j]=Bytes;
 if(!eq(q,"ptr")||k(q-1)!='@'){putLoad(j);put(BufOp,BufLen);n++;}
 continue;}
 if(!mut&&types.isSlice(ty)&&types.isSlice(types.a(ty))&&types.a(types.a(ty))==Byte){
 // [[u8]] -> struct iovec { void *iov_base; size_t iov_len; }[cnt] + cnt
 int cnt=bind(-1,U64),arr=bind(-1,U64),idx=bind(-1,U64),seg=bind(-1,types.a(ty));
 putLoad(j);put(BufOp,BufLen);put(Store,cnt);
 put(Load,cnt);put(Push,0,16);put('*',U64);put(Push,0,16);put('+',U64);
 made();put(Store,arr);
 put(Push);put(Store,idx);
 int top=h->no;
 put(Load,idx);put(Load,cnt);put('<',U64);int done=put(Zero);
 putLoad(j);put(Load,idx);put(BufOp,BufGet);put(Store,seg);
 put(Load,arr);put(Load,idx);put(Push,0,16);put('*',U64);
 put(Load,seg);put(Dup);put(BufOp,BufLen);put(BufOp,BufIntoStr);put(Push,0,8);put('+',U64);
 put(MemOp,MemStoreU64);put(Drop);
 put(Load,arr);put(Load,idx);put(Push,0,16);put('*',U64);put(Push,0,8);put('+',U64);
 put(Load,seg);put(BufOp,BufLen);
 put(MemOp,MemStoreU64);put(Drop);
 put(Load,idx);put(Push,0,1);put('+',U64);put(Store,idx);
 put(Jump,top);patch(done);
 put(Load,arr);put(Load,cnt);n+=2;continue;}
 if(types.isSlice(ty)&&(types.a(ty)==U64||types.a(ty)==I64)){ // the words themselves, so what C writes there is seen
 int q=self->fields[j]-1;if(eq(q,"mut"))q--;
 putLoad(j);put(MemOp,MemBufDataPtr);n++;
 if(!eq(q,"ptr")||k(q-1)!='@'){putLoad(j);put(BufOp,BufLen);n++;}
 continue;}
 n++;
 int texts=!mut?textList(ty):-1;
 if(texts>=0){ // char*[], with a null at the end
 if(texts){putLoad(j);put(Field,0);put(Store,texts=bind(-1,U64));}
 auto list=[&]{if(texts)put(Load,texts);else putLoad(j);};
 int all=memory[j]=bind(-1,U64),at=bind(-1,U64);
 list();put(BufOp,BufLen);put(Push,0,8);put('*',U64);put(Push,0,8);put('+',U64);made();put(Store,all);
 put(Push);put(Store,at);
 int top=h->no;auto place=[&]{put(Load,all);put(Load,at);put(Push,0,8);put('*',U64);};
 put(Load,at);list();put(BufOp,BufLen);put('<',U64);int done=put(Zero);
 place();list();put(Load,at);put(BufOp,BufGet);put(RtOp,RtPath);put(MemOp,MemStoreU64);put(Drop);
 put(Load,at);put(Push,0,1);put('+',U64);put(Store,at);put(Jump,top);patch(done);
 place();put(Push);put(MemOp,MemStoreU64);put(Drop);put(Load,all);continue;}
 if(mut&&integer(ty)){ // the word at the address of the argument
 kind[j]=Scalar;memory[j]=room(8);
 CopyC c{__ffs(widthOf(ty))-1,0,1,0,0,0,isSigned(ty),false};
 put(Load,j);put(Push,0,8);put('-',U64);put(Load,memory[j]);put(RtOp,RtCopyC,c.bits());put(Drop);put(Load,memory[j]);continue;}
 if(!mut&&(integer(ty)||ty==Bool)){
 if(peek>=0&&j==3){put(Load,peek);int other=put(Zero);put(Load,seen);int end=put(Jump);patch(other);putLoad(j);patch(end);continue;}
 putLoad(j);
 if(call.result==Sleep){ // microseconds, as seconds and nanoseconds
 int us=bind(-1,U64),part=memory[j]=room(16);put(Store,us);
 put(Load,part);put(Push,0,0);put(Load,us);put(Push,0,1000000);put('/',U64);put(MemOp,MemStoreU64);put(Drop);
 put(Load,part);put(Push,0,8);put(Load,us);put(Push,0,1000000);put('%',U64);put(Push,0,1000);put('*',U64);
 put(MemOp,MemStoreU64);put(Drop);put(Load,part);}
 continue;}
 if(!mut&&ty==Str){putLoad(j);put(RtOp,RtPath);continue;}
 if(mut&&(keeps()||call.number==Routine+22)&&types.kind(ty)==OptionOf&&handleWord(types.a(ty))==0){ // the address of the pointer in it, null for None
 int in=bind(-1,U64);kind[j]=Handle;memory[j]=room(8);
 putLoad(j);put(Field,0);int none=put(Zero);putLoad(j);put(Field,1);put(Field,0);int end=put(Jump);patch(none);put(Push);patch(end);put(Store,in);
 put(Load,memory[j]);put(Push);put(Load,in);put(MemOp,MemStoreU64);put(Drop);put(Load,memory[j]);continue;}
 if(!mut&&types.kind(ty)==OptionOf){
 // None is the null pointer. Some is the word of a handle whose field is priv, else the address
 // of the record.
 int in=types.a(ty),decl=nominal(in),word=decl>=0&&(d[decl].tag==Enum||d[decl].privs&1)?handleWord(in):-1;
 if(word<0&&(decl<0||d[decl].tag!=Struct||(size=sizeC(in,align))<=0)){fail(5,x);return;}
 putLoad(j);put(Field,0);int none=put(Zero);putLoad(j);put(Field,1);
 if(word>=0)put(Field,word);
 else{
 int from=bind(-1,in);put(Store,from);memory[j]=room((size+7)/8*8);
 copyC(from,memory[j],in,0,false,x);put(Load,memory[j]);}
 int end=put(Jump);patch(none);put(Push);patch(end);continue;}
 int word=mut?-1:handleWord(ty);
 if(word>=0){putLoad(j);put(Field,word);continue;}
 if((size=sizeC(ty,align))<=0||types.kind(ty)==ArrayOf){fail(5,x);return;}
 int from=bind(-1,ty);putLoad(j);put(Store,from);memory[j]=room((size+7)/8*8);
 copyC(from,memory[j],ty,0,false,x);
 if(mut)kind[j]=Record;
 put(Load,memory[j]);}
 if(call.at==End)extra();
 if(call.result==Terminal){put(Push,0,0x5401);put(Push,0,64);made();n+=2;} // ioctl(fd, TCGETS, termios)
 for(int j=0;j<call.zeros;j++){put(Push);n++;}
 if(n-any>(indirect?MaxCWords:6)){fail(8,x);return;}
 if(indirect){
 put(RtOp,RtCallC,n-1);
 if(widthOf(self->ret)==4&&integer(self->ret)){ // C leaves the upper half of rax undefined
 put(Push,0,0xffffffffll);put('&',U64);
 if(self->ret==I32){put(Push,0,0x80000000ll);put('^',U64);put(Push,0,0x80000000ll);put('-',I64);}}}
 else if(call.result==Localtime){
 if(n!=2||any){fail(4,x);return;}
 put(RtOp,RtLocaltime);}
 else if(!any&&call.number>=Routine){
 int which=call.number-Routine;if(n!=processCalls[which].args){fail(5,x);return;}
 put(RtOp,RtProcess,which);}
 else if(call.result==Affinity){
 if(n!=3||any){fail(4,x);return;}
 put(RtOp,RtAffinity);}
 else if(call.result==Config){
 // Of all names only the count of CPUs is known, and std.rt asks for no other.
 if(n!=1||any){fail(4,x);return;}
 if(d[self->owner].space!=StdRuntimeSpace){fail(5,x);return;}
 put(RtOp,RtOnlineCpus);}
 else put(RtOp,RtSyscall,(brief&&(any||call.number==16||call.number==44||call.number==46||call.number==157)?SyscallAsks:0)|U(n-any)<<32|(any?0xffffffffu:unsigned(call.number)));
 int got=bind(-1,I64),ret=self->ret;put(Store,got);
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j];
 if(kind[j]==Bytes){putLoad(j);put(Load,memory[j]);put(RtOp,RtBytesBack);put(Drop);}
 else if(kind[j]==Scalar){
 CopyC c{__ffs(widthOf(ty))-1,0,1,0,0,0,isSigned(ty),true};
 put(Load,j);put(Push,0,8);put('-',U64);put(Load,memory[j]);put(RtOp,RtCopyC,c.bits());put(Drop);}
 else if(kind[j]==Handle){
 put(Load,j);put(Load,memory[j]);put(LoadInd);int none=put(Zero);
 put(Push,0,1);put(Load,memory[j]);put(LoadInd);put(Pack,1);put(Pack,2);int end=put(Jump);
 patch(none);put(Push);put(Pack,1);patch(end);put(StoreInd,ty);}
 else if(kind[j]==Record){int to=bind(-1,ty);putLoad(j);put(Store,to);copyC(to,memory[j],ty,0,true,x);}}
 // recvmsg of ktls_recv fills the first buffer of msg_iov and msg_control, both made by packedOut().
 if(keeps()&&!any&&call.number==47&&d[self->owner].space==StdOsSpace&&eq(d[self->owner].name,"KtlsSys")){
 put(Load,memory[1]);put(Push,0,16);put('+',U64);put(LoadInd);put(LoadInd);packedBack(*this);
 put(Load,memory[1]);put(Push,0,32);put('+',U64);put(LoadInd);packedBack(*this);}
 // And read of term_exit_read_owned_once, its only caller, fills its second argument.
 if(keeps()&&!any&&call.number==0&&d[self->owner].space==StdRuntimeSpace&&eq(d[self->owner].name,"TermExitSigSys")&&eq(self->name,"read_ptr")){
 putLoad(1);put(Field,0);int null=put(Zero);putLoad(1);put(Field,1);put(Field,0);packedBack(*this);patch(null);}
 if(stood>=0)put(HeapReset,stood);
 if(ret!=Unit&&!integer(ret)){fail(5,x);return;}
 // The kernel returns -errno. C returns -1 and keeps the code in errno.
 int row=self->fails,error=row?types.a(row):0,decl=error?nominal(error):-1;
 if(row&&(types.b(row)||decl<0||!eq(d[decl].name,"Errno")||d[decl].count!=1)){fail(5,x);return;}
 if(call.result==Terminal){put(Load,got);put(Push);put(Eq,I64);put(Store,got);}
 else if(call.result==Code){put(Load,got);put(Neg,I64);put(Store,got);}
 if(call.result==Random){ // 0 for success, and EIO for more than 256 bytes
 put(Push);put(Load,got);put('<',I64);int failed=put(Zero);put(Push);put(Store,got);patch(failed);
 put(Push,0,256);putLoad(0);put(BufOp,BufLen);put('<',U64);int few=put(Zero);put(Push,0,U(-5ll));put(Store,got);patch(few);}
 if(call.result!=Terminal&&call.result!=Code&&call.result!=Localtime&&!indirect&&(row||isSigned(ret)||ret==U64)){
 put(Load,got);put(Push,0,U(-4095ll));put(Ge,U64);int fine=put(Zero);
 if(keeps()){ // only std can ask for it
 put(MemOp,MemTlsAddr,ErrnoWord);put(Push);put(Load,got);put(Neg,I64);put(MemOp,MemStoreU64);put(Drop);}
 if(row){put(Load,got);put(Neg,I64);put(Pack,1);wrap(error,x);}
 else{put(Push,0,call.result==NullOnError?0:-1ll);put(Store,got);}
 patch(fine);}
 if(peek>=0){ // 0 is success here
 put(Load,peek);int other=put(Zero);put(Load,got);int fine=put(Zero),failed=put(Jump);
 patch(fine);put(Load,seen);put(LoadInd);put(Store,got);patch(other);patch(failed);}
 if(ret==Unit)put(Push);else put(Load,got);}
