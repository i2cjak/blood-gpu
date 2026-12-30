#pragma once
// An operation of an extern service is a function that makes the system call its C symbol stands
// for. It gets its arguments and its provider like any operation, and ignores the provider, which
// is 0 unless a layer implements the service. A symbol or type it does not know is an error of the
// operation, and so of the programs that call it.
// Where the C function and the system call differ: `zeros` arguments of 0 follow the written ones,
// and `extra` goes in at place `at` (End: after them, before the zeros).
enum{End=15,
 Usual,Code,  // -1 on failure, or the error code itself
 NullOnError,     // 0 on failure
 Terminal,Sleep}; // isatty, usleep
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
 S("getcwd",79,0,-1,0,NullOnError)S("isatty",16,0,-1,0,Terminal)S("usleep",35,1,-1,0,Sleep)
#undef S
 return {};}
// The size and alignment of a type in C, or -1.
D __noinline__ int Lower::sizeC(int ty,int&align,int level){
 if(ty==Bool)return align=1;
 if(integer(ty)||floating(ty))return align=floating(ty)?ty==F64?8:4:widthOf(ty);
 if(level>4)return -1;
 if(types.kind(ty)==ArrayOf){int one=sizeC(types.a(ty),align,level+1);return one<0?-1:one*types.b(ty);}
 int args[MaxFields]={},decl=nominal(ty,args),size=0;align=1;
 if(decl<0||d[decl].tag!=Struct||!(d[decl].flags&(LikeC|Bare)))return -1;
 for(int j=0;j<d[decl].count;j++){
 int own=1,one=sizeC(types.subst(d[decl].types[j],args),own,level+1);if(one<0)return -1;
 size=(size+own-1)/own*own+one;if(own>align)align=own;}
 return (size+align-1)/align*align;}
// Copies the record in local `record` to the C struct in local `memory`, or back.
D __noinline__ void Lower::copyC(int record,int memory,int ty,int at,bool back,int x,int rows,int stride){
 int args[MaxFields]={},decl=nominal(ty,args);
 if(decl<0||r->error)return;
 Decl&e=d[decl];
 for(int j=0,run=1;j<e.count&&!r->error;j+=run){
 int part=types.subst(e.types[j],args),align=1,size=sizeC(part,align),word=j,from=record;run=1;
 at=(at+align-1)/align*align;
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
 return e.tag==Enum&&e.count==1&&eq(e.name,"CStr")&&e.width(0)==1?1:-1;} // after the variant
D __noinline__ void Lower::external(){
 constexpr int Scalar=1,Bytes=2,Record=3;
 int x=self->intrinsic,n=0,memory[MaxFields],kind[MaxFields];
 if(k(x)==Text&&eq(x,"getauxval")){
 if(self->count!=1||self->types[0]!=U64||self->ret!=U64||self->muts||self->fails){fail(5,x);return;}
 load(0);emit(RtOp,RtAuxValue);return;}
 bool any=k(x)==Text&&eq(x,"syscall"); // its first argument is the number
 SystemCall call;
 if(!any){if(k(x)==Text)call=systemCall(*this,x);if(call.number<0){fail(5,x);return;}}
 else if(!self->count||self->types[0]!=I64){fail(5,x);return;}
 auto extra=[&]{emit(Push,0,call.extra);n++;};
 // C memory of its own for an argument that crosses as a pointer.
 auto room=[&](int size){int id=bind(-1,U64);emit(Push,0,size);emit(MemOp,MemAlloc);emit(Store,id);return id;};
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j],align=1,size;bool mut=self->muts>>j&1;kind[j]=0;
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
 n++;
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
 if(n-any>6){fail(8,x);return;}
 emit(RtOp,RtSyscall,U(n-any)<<32|(any?0xffffffffu:unsigned(call.number)));
 int got=bind(-1,I64),ret=self->ret;emit(Store,got);
 for(int j=0;j<self->count&&!r->error;j++){
 int ty=self->types[j];
 if(kind[j]==Bytes){load(j);emit(Load,memory[j]);emit(RtOp,RtBytesBack);emit(Drop);}
 else if(kind[j]==Scalar){
 CopyC c{__ffs(widthOf(ty))-1,0,1,0,0,0,isSigned(ty),true};
 emit(Load,j);emit(Push,0,8);emit('-',U64);emit(Load,memory[j]);emit(RtOp,RtCopyC,c.bits());emit(Drop);}
 else if(kind[j]==Record){int to=bind(-1,ty);load(j);emit(Store,to);copyC(to,memory[j],ty,0,true,x);}}
 if(ret!=Unit&&!integer(ret)){fail(5,x);return;}
 // The kernel returns -errno. C returns -1 and keeps the code in errno.
 int row=self->fails,error=row?types.a(row):0,decl=error?nominal(error):-1;
 if(row&&(types.b(row)||decl<0||!eq(d[decl].name,"Errno")||d[decl].count!=1)){fail(5,x);return;}
 if(call.result==Terminal){emit(Load,got);emit(Push);emit(Eq,I64);emit(Store,got);}
 else if(call.result==Code){emit(Load,got);emit(Neg,I64);emit(Store,got);}
 else if(row||isSigned(ret)||ret==U64){
 emit(Load,got);emit(Push,0,-4095ll);emit(Ge,U64);int fine=emit(Zero);
 if(row){emit(Load,got);emit(Neg,I64);emit(Pack,1);wrap(error,x);}
 else{emit(Push,0,call.result==NullOnError?0:-1ll);emit(Store,got);}
 patch(fine);}
 if(ret==Unit)emit(Push);else emit(Load,got);}
