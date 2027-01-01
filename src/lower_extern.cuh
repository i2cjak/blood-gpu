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
 Affinity,Config}; // sched_getaffinity, sysconf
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
 S("pthread_sigmask",14,0,End,8,Code)S("posix_fallocate",285,0,1,0,Code)S("futimens",280,1,1)
 S("select",23)S("nanosleep",35)S("waitid",247,1)S("sigprocmask",14,0,End,8)S("ppoll",271,0,End,8)S("getentropy",318,1,-1,0,Random)
 S("getcwd",79,0,-1,0,NullOnError)S("isatty",16,0,-1,0,Terminal)S("usleep",35,1,-1,0,Sleep)
 S("localtime_r",0,0,-1,0,Localtime)S("execve",59)
#define P(j,name) S("posix_spawn" name,Routine+j,0,-1,0,Code)
 P(0,"p")P(1,"_file_actions_init")P(2,"_file_actions_destroy")P(3,"_file_actions_addopen")P(4,"_file_actions_adddup2")
 P(5,"attr_init")P(6,"attr_destroy")P(7,"attr_setflags")P(8,"attr_setpgroup")P(9,"attr_setsigmask")P(10,"attr_setsigdefault")
#undef P
 S("sigaction",Routine+11)S("signal",Routine+12)S("raise",Routine+13)S("tcgetattr",Routine+14)S("tcsetattr",Routine+15)S("cfmakeraw",Routine+16)
 S("getifaddrs",Routine+17)S("freeifaddrs",Routine+18)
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
 load(0);load(1);int none=emit(Zero);load(1);emit(Field,1);int end=emit(Jump);patch(none);emit(Push);patch(end);
 // The job can store what it made in a local of its parent, which the signature of this call does
 // not show. So what it leaves on the heap stays.
 int job=bind(-1,U64);emit(Pack,2);emit(Store,job);emit(Load,job);emit(CallSlot,1,0);emit(Drop);emit(Load,job);emit(MemOp,MemSettle);}
constexpr U ErrnoWord=RtBss+8*255; // the last state slot, which std.rt.STATE_* leaves free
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
// Only a few operations of std ask for one. They are compiled once, when std is loaded.
D __noinline__ void Lower::callback(int name){
 int found=-1;
 for(int j=0;j<r->nf&&found<0;j++){
 Decl&e=d[j];
 if(e.tag!=Fn||e.intrinsic||e.generics)continue;
 int at=e.name-1;while(k(at)=='.')at-=2;
 while(eq(at-1,W("pub"))||eq(at-1,W("priv")))at--;
 for(int p=attributesFrom(*this,at);p+3<at;p++)
 if(k(p)=='@'&&eq(p+1,"c_fn")&&k(p+2)=='('&&same(p+4,name))found=j;}
 if(found<0){fail(5,name);return;}
 Decl&e=d[found];
 bool plain=e.count<=6&&!e.fails&&!e.muts&&(e.ret==Unit||e.ret==I32||e.ret==U64);
 for(int j=0;j<e.count;j++)plain&=e.types[j]==I32||e.types[j]==U32||e.types[j]==U64;
 for(int j=0;j<e.needs;j++)plain&=isExtern(*this,e.need[j]); // whose provider is 0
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
 l.load(0);int none=l.emit(Zero);
 l.emit(Push,0,MaxBlock);l.load(0);l.emit('/',U64);l.load(1);l.emit('<',U64);int fits=l.emit(Zero);
 l.emit(Push);end=l.emit(Jump,end);l.patch(none);l.patch(fits);
 l.load(0);l.load(1);l.emit('*',U64);l.emit(Store,size);
 cBlock(l,size,to);
 // as a slice of words, by its address
 l.emit(Load,to);l.emit(Load,size);l.emit(Push,0,7);l.emit('+',U64);l.emit(Push,0,8);l.emit('/',U64);l.emit(Pack,2);
 l.emit(Push,0,8);l.emit('+',U64);l.emit(Pack,1);l.emit(Push,0,8);l.emit('+',U64);l.emit(ByteOp,ByteZero);l.emit(Drop);}
 else{
 l.load(1);l.emit(Store,size);
 l.emit(Push,0,MaxBlock);l.load(1);l.emit('<',U64);int fits=l.emit(Zero);l.emit(Push);end=l.emit(Jump,end);l.patch(fits);
 l.load(0);int null=l.emit(Zero);l.load(1);int nothing=l.emit(Zero);
 l.load(0);l.emit(Push,0,16);l.emit('-',U64);l.emit(Push);l.emit(MemOp,MemLoadU64);l.load(0);l.emit(Push,0,BlockMark);l.emit('^',U64);l.emit(Eq,U64);
 int foreign=l.emit(Zero),some=l.emit(Jump);l.patch(foreign);l.emit(Push);l.emit(Push);l.emit(MemOp,MemTrap);l.emit(Drop);int stopped=l.emit(Jump);
 l.patch(nothing);l.emit(Push);end=l.emit(Jump,end);l.patch(null);l.patch(some);l.patch(stopped);
 cBlock(l,size,to);
 l.load(0);int fresh=l.emit(Zero);
 auto old=[&]{l.load(0);l.emit(Push,0,8);l.emit('-',U64);l.emit(Push);l.emit(MemOp,MemLoadU64);};
 old();l.emit(Load,size);l.emit('<',U64);int shorter=l.emit(Zero);old();l.emit(Store,size);l.patch(shorter);
 l.emit(Load,to);l.emit(Push);l.load(0);l.emit(Push);l.emit(Load,size);l.emit(MemOp,MemCopy);l.emit(Drop);l.patch(fresh);}
 l.emit(Load,to);l.patchChain(end);return true;}
D __noinline__ void Lower::external(){
 constexpr int Scalar=1,Bytes=2,Record=3,Handle=4;
 int x=self->intrinsic,n=0,memory[MaxFields],kind[MaxFields];
 // Never dispatch a non-Linux operation by its C symbol, even for a known syscall.
 if(self->flags&OtherTarget){emit(Push);emit(Push);emit(MemOp,MemTrap);return;}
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
 load(0);emit(Field,0);emit(LinuxOp,LinuxGetenv);emit(Store,ptr);
 emit(Load,ptr);int missing=emit(Zero);
 emit(Push,0,1);emit(Push);emit(Load,ptr);emit(Pack,2);emit(Pack,2);
 int end=emit(Jump);patch(missing);emit(Push);emit(Pack,1);patch(end);return;}
 if(k(x)==Text&&eq(x,"blood_arg")){ // std.os.Argv.get: an argument after the program's name
  if(!keeps()||self->count!=1||self->types[0]!=U64||self->muts||self->fails||
     types.kind(self->ret)!=OptionOf||types.a(self->ret)!=Str){fail(5,x);return;}
  // std.rt.arg_at replaces bytes that are no UTF-8. This item is compiled once, when std is loaded.
  for(int j=0;j<r->nf;j++){
  Decl&e=d[j];
  if(e.tag==Fn&&e.space==StdRuntimeSpace&&e.count==1&&e.types[0]==U64&&e.ret==self->ret&&!e.fails&&!e.needs&&eq(e.name,"arg_at")){
  load(0);emit(Invoke,j,1);return;}}
  fail(5,x);return;}
 if(k(x)==Text&&eq(x,"__errno_location")){
  int to=types.kind(self->ret)==OptionOf?types.a(self->ret):0;
  if(!keeps()||self->count||self->fails||!to||handleWord(to)!=0){fail(5,x);return;}
  emit(Push,0,1);emit(Push,0,ErrnoWord);emit(Pack,1);emit(Pack,2);return;}
 // There is no dynamic linker, so no optional symbol or library is found, and there is no error to
 // tell. Nothing runs at the exit of a thread or in a forked child either. Only the lock
 // diagnostics of std ask for that, and they go on without it when these fail.
 if(k(x)==Text&&keeps()&&!self->fails){
  int answer=eq(x,"dlsym")||eq(x,"dlopen")||eq(x,"dlerror")||eq(x,"dlclose")?0:eq(x,"pthread_key_create")?11:eq(x,"pthread_setspecific")?22:eq(x,"pthread_atfork")?12:-1;
  if(answer>=0&&(self->ret==U64||self->ret==I32)){emit(Push,0,answer);return;}}
 // So nothing can have been kept under a key either.
 if(k(x)==Text&&keeps()&&eq(x,"pthread_getspecific")&&self->count==1&&self->types[0]==U32&&types.kind(self->ret)==OptionOf&&!self->muts&&!self->fails){emit(Push);emit(Pack,1);return;}
 // The only thread is known by the address of its block.
 if(k(x)==Text&&keeps()&&eq(x,"pthread_self")&&!self->count&&self->ret==U64&&!self->fails){emit(MemOp,MemTlsAddr);return;}
 if(x==self->name&&keeps()&&self->space==StdRuntimeSpace&&!self->count&&!self->fails&&handleWord(self->ret)==0&&
    k(x-2)==')'&&eq(t[x-2].mate-1,"c_symbol")){
  // Null, for a hook that is never called: the profile is off (runtimeBody), and pthread_key_create and
  // pthread_atfork above turn the other two down. A signal handler must not be null, so the rest is refused.
  int name=t[x-2].mate+2; // after the bracket and the quote
  if(eq(name,"blood_rt_profile_exit")||eq(name,"blood_rt_lockdep_tls_dtor")||eq(name,"blood_rt_lockdep_atfork_child")){
   emit(Push);emit(Pack,1);return;}}
 // The address of a function of std that C calls, such as a signal handler: @c_symbol("n") of @c_fn("n").
 // One for another system is a trap below, as its other operations are.
 if(x==self->name&&keeps()&&!self->count&&!self->fails&&handleWord(self->ret)==0&&k(x-2)==')'&&eq(t[x-2].mate-1,"c_symbol")&&!elsewhere(*this)){
  callback(t[x-2].mate+2);return;}
 if(k(x)==Text&&eq(x,"strlen")){ // the length word of a copy
  int word=self->count==1?handleWord(self->types[0]):-1;
  if(!keeps()||word<0||self->ret!=U64||self->muts||self->fails){fail(5,x);return;}
  load(0);emit(Field,word);emit(RtOp,RtStrFromCstr);emit(LoadInd);return;}
 if(k(x)==Text&&eq(x,"getpagesize")){
  if(self->count||self->ret!=I32||self->fails){fail(5,x);return;}
  emit(Push,0,4096);return;}
 if(k(x)==Text&&eq(x,"posix_memalign")){
  if(self->count!=3||self->types[0]!=U64||self->types[1]!=U64||self->types[2]!=U64||self->muts!=1||self->ret!=I32||self->fails){fail(5,x);return;}
  // EINVAL unless the alignment is a power of two and holds a pointer.
  load(1);emit(Push,0,8);emit('<',U64);int large=emit(Zero);emit(Push,0,22);int small=emit(Jump);patch(large);
  load(1);load(1);emit(Push,0,1);emit('-',U64);emit('&',U64);int power=emit(Zero);emit(Push,0,22);int other=emit(Jump);patch(power);
  int own=keeps()?BlockHead:0,full=-1;
  if(own){emit(Push,0,MaxBlock);load(1);load(2);emit('|',U64);emit('<',U64);int fits=emit(Zero);emit(Push,0,12);full=emit(Jump);patch(fits);} // ENOMEM
  emit(Load,0);load(2);load(1);emit('+',U64);if(own){emit(Push,0,own);emit('+',U64);}
  emit(MemOp,MemAlloc);load(1);emit('+',U64);emit(Push,0,own?own-1:1);emit(own?'+':'-',U64);
  emit(Push);load(1);emit(Num::Intrinsic,U64,Num::WrapSub);emit('&',U64);emit(StoreInd,U64);
  if(own){int to=bind(-1,U64),size=bind(-1,U64);load(0);emit(Store,to);load(2);emit(Store,size);cBlock(*this,size,to,true);}
  emit(Push);patch(small);patch(other);if(full>=0)patch(full);return;}
 if(k(x)==Text&&eq(x,"blood_rt_run_job")){runJob(x);return;}
 if(k(x)==Text&&resized(*this,x))return;
 if(k(x)==Text&&eq(x,"getauxval")){
 if(self->count!=1||self->types[0]!=U64||self->ret!=U64||self->muts||self->fails){fail(5,x);return;}
 load(0);emit(RtOp,RtAuxValue);return;}
 bool any=k(x)==Text&&eq(x,"syscall"); // its first argument is the number
 SystemCall call;
 // `@indirect fn f(address: u64, ..)` calls the C function at the address.
 int mark=x-2;if(eq(mark,"priv")||eq(mark,"pub"))mark--;
 bool indirect=x==self->name&&eq(mark,"indirect")&&k(mark-1)=='@';
 if(indirect){
 if(!self->count||self->types[0]!=U64||self->fails||(self->ret!=U64&&self->ret!=I64&&self->ret!=U32&&self->ret!=I32&&self->ret!=Unit)){fail(5,x);return;}
 any=true;}
 else if(!any){if(k(x)==Text)call=systemCall(*this,x);if(call.number<0){
 if(!keeps()||!elsewhere(*this)){fail(5,x);return;}
 emit(Push);emit(Push);emit(MemOp,MemTrap);return;}
 // These list only what std reads: the flags and the address of each interface.
 if(call.number>=Routine+17&&!keeps()){fail(5,x);return;}}
 else if(!self->count||self->types[0]!=I64){fail(5,x);return;}
 // Of a list of texts: 0 for a slice, 1 for a Vec, whose only field is the list, else -1.
 auto textList=[&](int ty){return types.isSlice(ty)&&types.a(ty)==Str?0:vecElement(*this,ty)==Str?1:-1;};
 auto extra=[&]{emit(Push,0,call.extra);n++;};
 // C memory of its own for an argument that crosses as a pointer.
 auto room=[&](int size){int id=bind(-1,U64);emit(Push,0,size);emit(MemOp,MemAlloc);emit(Store,id);return id;};
 // A NUL inside a path or word is EINVAL where the operation can fail, and a trap in RtPath elsewhere.
 if(keeps()&&self->fails)for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j],at=0,top=0,end=0;int texts=textList(ty);bool list=texts>=0;auto all=[&]{load(j);if(texts)emit(Field,0);};
 if((ty!=Str&&!list)||self->muts>>j&1)continue;
 if(list){at=bind(-1,U64);emit(Push);emit(Store,at);top=h->no;emit(Load,at);all();emit(BufOp,BufLen);emit('<',U64);end=emit(Zero);}
 if(list){all();emit(Load,at);emit(BufOp,BufGet);}else load(j);
 emit(RtOp,RtPath,1);int nul=emit(Zero),fine=emit(Jump);patch(nul);
 emit(Push,0,22);emit(Pack,1);wrap(types.a(self->fails),x);patch(fine);
 if(list){emit(Load,at);emit(Push,0,1);emit('+',U64);emit(Store,at);emit(Jump,top);patch(end);}}
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j],align=1,size;bool mut=self->muts>>j&1;kind[j]=0;
 // C reads no str and no view, but std has its own rule: it passes str for a path. Only a handle
 // may be moved here. Blood passes a moved record by value, which is not done yet.
 if((!keeps()&&(ty==Str||self->views>>j&1))||(self->moves>>j&1&&handleWord(ty)<0)){fail(5,self->fields[j]);return;}
 if(j==call.at)extra();
 if(types.isSlice(ty)&&types.a(ty)==Byte){ // pointer and size, or with @ptr the pointer. A slice keeps a word per byte
 int q=self->fields[j]-1;if(eq(q,"mut"))q--;
 int all=memory[j]=bind(-1,U64);load(j);emit(Dup);emit(BufOp,BufLen);emit(BufOp,BufIntoStr);emit(Push,0,8);emit('+',U64);
 emit(Store,all);emit(Load,all);n++;if(mut)kind[j]=Bytes;
 if(!eq(q,"ptr")||k(q-1)!='@'){load(j);emit(BufOp,BufLen);n++;}
 continue;}
 if(!mut&&types.isSlice(ty)&&types.isSlice(types.a(ty))&&types.a(types.a(ty))==Byte){
 // [[u8]] -> struct iovec { void *iov_base; size_t iov_len; }[cnt] + cnt
 int cnt=bind(-1,U64),arr=bind(-1,U64),idx=bind(-1,U64),seg=bind(-1,types.a(ty));
 load(j);emit(BufOp,BufLen);emit(Store,cnt);
 emit(Load,cnt);emit(Push,0,16);emit('*',U64);emit(Push,0,16);emit('+',U64);
 emit(MemOp,MemAlloc);emit(Store,arr);
 emit(Push);emit(Store,idx);
 int top=h->no;
 emit(Load,idx);emit(Load,cnt);emit('<',U64);int done=emit(Zero);
 load(j);emit(Load,idx);emit(BufOp,BufGet);emit(Store,seg);
 emit(Load,arr);emit(Load,idx);emit(Push,0,16);emit('*',U64);
 emit(Load,seg);emit(Dup);emit(BufOp,BufLen);emit(BufOp,BufIntoStr);emit(Push,0,8);emit('+',U64);
 emit(MemOp,MemStoreU64);emit(Drop);
 emit(Load,arr);emit(Load,idx);emit(Push,0,16);emit('*',U64);emit(Push,0,8);emit('+',U64);
 emit(Load,seg);emit(BufOp,BufLen);
 emit(MemOp,MemStoreU64);emit(Drop);
 emit(Load,idx);emit(Push,0,1);emit('+',U64);emit(Store,idx);
 emit(Jump,top);patch(done);
 emit(Load,arr);emit(Load,cnt);n+=2;continue;}
 if(types.isSlice(ty)&&(types.a(ty)==U64||types.a(ty)==I64)){ // the words themselves, so what C writes there is seen
 int q=self->fields[j]-1;if(eq(q,"mut"))q--;
 load(j);emit(MemOp,MemBufDataPtr);n++;
 if(!eq(q,"ptr")||k(q-1)!='@'){load(j);emit(BufOp,BufLen);n++;}
 continue;}
 n++;
 int texts=!mut?textList(ty):-1;
 if(texts>=0){ // char*[], with a null at the end
 if(texts){load(j);emit(Field,0);emit(Store,texts=bind(-1,U64));}
 auto list=[&]{if(texts)emit(Load,texts);else load(j);};
 int all=memory[j]=bind(-1,U64),at=bind(-1,U64);
 list();emit(BufOp,BufLen);emit(Push,0,8);emit('*',U64);emit(Push,0,8);emit('+',U64);emit(MemOp,MemAlloc);emit(Store,all);
 emit(Push);emit(Store,at);
 int top=h->no;auto place=[&]{emit(Load,all);emit(Load,at);emit(Push,0,8);emit('*',U64);};
 emit(Load,at);list();emit(BufOp,BufLen);emit('<',U64);int done=emit(Zero);
 place();list();emit(Load,at);emit(BufOp,BufGet);emit(RtOp,RtPath);emit(MemOp,MemStoreU64);emit(Drop);
 emit(Load,at);emit(Push,0,1);emit('+',U64);emit(Store,at);emit(Jump,top);patch(done);
 place();emit(Push);emit(MemOp,MemStoreU64);emit(Drop);emit(Load,all);continue;}
 if(mut&&integer(ty)){ // the word at the address of the argument
 kind[j]=Scalar;memory[j]=room(8);
 CopyC c{__ffs(widthOf(ty))-1,0,1,0,0,0,isSigned(ty),false};
 emit(Load,j);emit(Push,0,8);emit('-',U64);emit(Load,memory[j]);emit(RtOp,RtCopyC,c.bits());emit(Drop);emit(Load,memory[j]);continue;}
 if(!mut&&(integer(ty)||ty==Bool)){
 load(j);
 if(call.result==Sleep){ // microseconds, as seconds and nanoseconds
 int us=bind(-1,U64),part=memory[j]=room(16);emit(Store,us);
 emit(Load,part);emit(Push,0,0);emit(Load,us);emit(Push,0,1000000);emit('/',U64);emit(MemOp,MemStoreU64);emit(Drop);
 emit(Load,part);emit(Push,0,8);emit(Load,us);emit(Push,0,1000000);emit('%',U64);emit(Push,0,1000);emit('*',U64);
 emit(MemOp,MemStoreU64);emit(Drop);emit(Load,part);}
 continue;}
 if(!mut&&ty==Str){load(j);emit(RtOp,RtPath);continue;}
 if(mut&&keeps()&&types.kind(ty)==OptionOf&&handleWord(types.a(ty))==0){ // the address of the pointer in it, null for None
 int in=bind(-1,U64);kind[j]=Handle;memory[j]=room(8);
 load(j);emit(Field,0);int none=emit(Zero);load(j);emit(Field,1);emit(Field,0);int end=emit(Jump);patch(none);emit(Push);patch(end);emit(Store,in);
 emit(Load,memory[j]);emit(Push);emit(Load,in);emit(MemOp,MemStoreU64);emit(Drop);emit(Load,memory[j]);continue;}
 if(!mut&&types.kind(ty)==OptionOf){
 // None is the null pointer. Some is the word of a handle whose field is priv, else the address
 // of the record.
 int in=types.a(ty),decl=nominal(in),word=decl>=0&&(d[decl].tag==Enum||d[decl].privs&1)?handleWord(in):-1;
 if(word<0&&(decl<0||d[decl].tag!=Struct||(size=sizeC(in,align))<=0)){fail(5,x);return;}
 load(j);emit(Field,0);int none=emit(Zero);load(j);emit(Field,1);
 if(word>=0)emit(Field,word);
 else{
 int from=bind(-1,in);emit(Store,from);memory[j]=room((size+7)/8*8);
 copyC(from,memory[j],in,0,false,x);emit(Load,memory[j]);}
 int end=emit(Jump);patch(none);emit(Push);patch(end);continue;}
 int word=mut?-1:handleWord(ty);
 if(word>=0){load(j);emit(Field,word);continue;}
 if((size=sizeC(ty,align))<=0||types.kind(ty)==ArrayOf){fail(5,x);return;}
 int from=bind(-1,ty);load(j);emit(Store,from);memory[j]=room((size+7)/8*8);
 copyC(from,memory[j],ty,0,false,x);
 if(mut)kind[j]=Record;
 emit(Load,memory[j]);}
 if(call.at==End)extra();
 if(call.result==Terminal){emit(Push,0,0x5401);emit(Push,0,64);emit(MemOp,MemAlloc);n+=2;} // ioctl(fd, TCGETS, termios)
 for(int j=0;j<call.zeros;j++){emit(Push);n++;}
 if(n-any>(indirect?MaxCWords:6)){fail(8,x);return;}
 if(indirect){
 emit(RtOp,RtCallC,n-1);
 if(widthOf(self->ret)==4&&integer(self->ret)){ // C leaves the upper half of rax undefined
 emit(Push,0,0xffffffffll);emit('&',U64);
 if(self->ret==I32){emit(Push,0,0x80000000ll);emit('^',U64);emit(Push,0,0x80000000ll);emit('-',I64);}}}
 else if(call.result==Localtime){
 if(n!=2||any){fail(4,x);return;}
 emit(RtOp,RtLocaltime);}
 else if(!any&&call.number>=Routine){
 int which=call.number-Routine;if(n!=processCalls[which].args){fail(5,x);return;}
 emit(RtOp,RtProcess,which);}
 else if(call.result==Affinity){
 if(n!=3||any){fail(4,x);return;}
 emit(RtOp,RtAffinity);}
 else if(call.result==Config){
 // Of all names only the count of CPUs is known, and std.rt asks for no other.
 if(n!=1||any){fail(4,x);return;}
 if(d[self->owner].space!=StdRuntimeSpace){fail(5,x);return;}
 emit(RtOp,RtOnlineCpus);}
 else emit(RtOp,RtSyscall,U(n-any)<<32|(any?0xffffffffu:unsigned(call.number)));
 int got=bind(-1,I64),ret=self->ret;emit(Store,got);
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j];
 if(kind[j]==Bytes){load(j);emit(Load,memory[j]);emit(RtOp,RtBytesBack);emit(Drop);}
 else if(kind[j]==Scalar){
 CopyC c{__ffs(widthOf(ty))-1,0,1,0,0,0,isSigned(ty),true};
 emit(Load,j);emit(Push,0,8);emit('-',U64);emit(Load,memory[j]);emit(RtOp,RtCopyC,c.bits());emit(Drop);}
 else if(kind[j]==Handle){
 emit(Load,j);emit(Load,memory[j]);emit(LoadInd);int none=emit(Zero);
 emit(Push,0,1);emit(Load,memory[j]);emit(LoadInd);emit(Pack,1);emit(Pack,2);int end=emit(Jump);
 patch(none);emit(Push);emit(Pack,1);patch(end);emit(StoreInd,ty);}
 else if(kind[j]==Record){int to=bind(-1,ty);load(j);emit(Store,to);copyC(to,memory[j],ty,0,true,x);}}
 if(ret!=Unit&&!integer(ret)){fail(5,x);return;}
 // The kernel returns -errno. C returns -1 and keeps the code in errno.
 int row=self->fails,error=row?types.a(row):0,decl=error?nominal(error):-1;
 if(row&&(types.b(row)||decl<0||!eq(d[decl].name,"Errno")||d[decl].count!=1)){fail(5,x);return;}
 if(call.result==Terminal){emit(Load,got);emit(Push);emit(Eq,I64);emit(Store,got);}
 else if(call.result==Code){emit(Load,got);emit(Neg,I64);emit(Store,got);}
 if(call.result==Random){ // 0 for success, and EIO for more than 256 bytes
 emit(Push);emit(Load,got);emit('<',I64);int failed=emit(Zero);emit(Push);emit(Store,got);patch(failed);
 emit(Push,0,256);load(0);emit(BufOp,BufLen);emit('<',U64);int few=emit(Zero);emit(Push,0,U(-5ll));emit(Store,got);patch(few);}
 if(call.result!=Terminal&&call.result!=Code&&call.result!=Localtime&&!indirect&&(row||isSigned(ret)||ret==U64)){
 emit(Load,got);emit(Push,0,U(-4095ll));emit(Ge,U64);int fine=emit(Zero);
 if(keeps()){ // only std can ask for it
 emit(Push,0,ErrnoWord);emit(Push);emit(Load,got);emit(Neg,I64);emit(MemOp,MemStoreU64);emit(Drop);}
 if(row){emit(Load,got);emit(Neg,I64);emit(Pack,1);wrap(error,x);}
 else{emit(Push,0,call.result==NullOnError?0:-1ll);emit(Store,got);}
 patch(fine);}
 if(ret==Unit)emit(Push);else emit(Load,got);}
