#!/usr/bin/env python3
"""Generates src/x86_process.cuh: what glibc does around fork, exec and signals, as machine code
without libc. Each function is a blob of its own, position independent and without relocations, and
goes into the extern operation that uses it.

--check fails when the header is not what this file makes. --test runs the blobs on this host and
compares each result with glibc's."""
import os,re,subprocess,sys,tempfile
C=r'''
typedef long I; typedef unsigned long U; typedef unsigned char B;
enum{EACCES_=13,ENOENT_=2,EBADF_=9,ENOMEM_=12,EINVAL_=22,EINTR_=4,ENAMETOOLONG_=36,ENODEV_=19,ENOTDIR_=20,ETIMEDOUT_=110,ESTALE_=116};
static inline __attribute__((always_inline)) I sys(I n,I a,I b,I c,I d){
 register I r10 __asm__("r10")=d;I r;
 __asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c),"r"(r10):"rcx","r11","memory");return r;}
// New memory, whose pages exist once they are written.
static inline __attribute__((always_inline)) I fresh(I size){
 register I r8 __asm__("r8")=-1;register I r9 __asm__("r9")=0;register I r10 __asm__("r10")=0x4022;I r;
 __asm__ volatile("syscall":"=a"(r):"a"(9L),"D"(0L),"S"(size),"d"(3L),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");return r;}
#define READ(p) ({__typeof__(*(p)) v_;__asm__ volatile("mov %1,%0":"=r"(v_):"m"(*(p)));v_;})
// The kernel's struct sigaction, and glibc's.
struct Kernel{U handler,flags,restorer,mask;};
struct Action{U handler,mask[16];int flags,pad;U restorer;};
#define Restorer 0x04000000ul
#define Restart 0x10000000ul
// The return from a handler. It goes into the blob behind the function.
#define RESTORE(to) __asm__("lea 77f(%%rip),%0; jmp 78f; .balign 8; 77: mov $15,%%eax; syscall; 78:":"=r"(to))
// posix_spawn_file_actions_t: the kernel's memory it owns, and how far that is in use. An action is
// {what, fd, flags or the source, mode}, and an open or a chdir has its path behind it.
struct Actions{B*at;U used;U rest[10];};
struct Todo{int what,fd,flags,mode;};
enum{Dup,Open,Chdir,Room=1<<20};
// posix_spawnattr_t, as glibc lays it out.
struct Attrs{short flags;int group;U defaults[16],mask[16];};
enum{ResetIds=1,SetGroup=2,SetDefaults=4,SetMask=8,VFork=64,SetSession=128};

// The arguments are on the operand stack, the last one first.
#define FN __attribute__((noinline,section(".text.entry"))) I

#ifdef MAKE_actions_init
FN entry(I*a){struct Actions*s=(void*)a[0];for(int j=0;j<10;j++)((U volatile*)s)[j]=0;return 0;}
#endif
#ifdef MAKE_actions_destroy
FN entry(I*a){struct Actions*s=(void*)a[0];if(s->at)sys(11,(I)s->at,Room,0,0);s->at=0;return 0;}
#endif
#if defined(MAKE_actions_open)||defined(MAKE_actions_dup)||defined(MAKE_actions_chdir)
static inline __attribute__((always_inline)) int bad(int fd){U limit[2];if(fd<0)return 1;return sys(97,7,(I)limit,0,0)==0&&(U)fd>=limit[0];}
static inline __attribute__((always_inline)) I add(struct Actions*s,int what,int fd,int flags,int mode,B*path){
 U n=0;if(path)while(READ(path+n++));
 U size=(sizeof(struct Todo)+n+7)&-8ul;
 if(!s->at){I p=fresh(Room);
  if((U)p>=-4095ul)return -ENOMEM_;s->at=(B*)p;s->used=0;}
 if(size>Room-s->used)return -ENOMEM_;
 struct Todo*t=(void*)(s->at+s->used);t->what=what;t->fd=fd;t->flags=flags;t->mode=mode;
 for(U j=0;j<n;j++)((B volatile*)(t+1))[j]=path[j];
 s->used+=size;return 0;}
#endif
#ifdef MAKE_actions_open // (actions, fd, path, flags, mode)
FN entry(I*a){if(bad(a[3]))return -EBADF_;return add((void*)a[4],Open,a[3],a[1],a[0],(B*)a[2]);}
#endif
#ifdef MAKE_actions_dup // (actions, from, to)
FN entry(I*a){if(bad(a[1])||bad(a[0]))return -EBADF_;return add((void*)a[2],Dup,a[0],a[1],0,0);}
#endif
#ifdef MAKE_attrs_init
FN entry(I*a){U volatile*s=(void*)a[0];for(int j=0;j<42;j++)s[j]=0;return 0;}
#endif
#ifdef MAKE_attrs_destroy
FN entry(I*a){return 0;}
#endif
#ifdef MAKE_attrs_flags // glibc also knows a scheduler and a cgroup, which have calls of their own
FN entry(I*a){if((short)a[0]&~(ResetIds|SetGroup|SetDefaults|SetMask|VFork|SetSession))return -EINVAL_;((struct Attrs*)a[1])->flags=a[0];return 0;}
#endif
#ifdef MAKE_attrs_group
FN entry(I*a){((struct Attrs*)a[1])->group=a[0];return 0;}
#endif
#if defined(MAKE_attrs_mask)||defined(MAKE_attrs_defaults)
FN entry(I*a){struct Attrs*s=(void*)a[1];U*from=(void*)a[0];
#ifdef MAKE_attrs_mask
 U volatile*to=s->mask;
#else
 U volatile*to=s->defaults;
#endif
 for(int j=0;j<16;j++)to[j]=from[j];return 0;}
#endif
#ifdef MAKE_action // (signal, struct sigaction or null, old)
FN entry(I*a){
 struct Kernel k,was;struct Action*in=(void*)a[1],*out=(void*)a[0];int number=a[2];
 if(number<=0||number>64||number==32||number==33)return -EINVAL_;
 if(in){k.handler=in->handler;k.flags=(unsigned)in->flags|Restorer;k.mask=in->mask[0];RESTORE(k.restorer);}
 I r=sys(13,number,in?(I)&k:0,out?(I)&was:0,8);
 if(!r&&out){out->handler=was.handler;out->mask[0]=was.mask;for(int j=1;j<16;j++)((U volatile*)out->mask)[j]=0;
  out->flags=was.flags;out->restorer=was.restorer;}
 return r;}
#endif
#ifdef MAKE_handler // signal(number, handler) -> the one before
FN entry(I*a){
 struct Kernel k,was;int number=a[1];
 if(a[0]==-1||number<=0||number>64||number==32||number==33)return -EINVAL_;
 k.handler=a[0];k.flags=Restart|Restorer;k.mask=1ul<<(number-1);RESTORE(k.restorer);
 I r=sys(13,number,(I)&k,(I)&was,8);return r?r:(I)was.handler;}
#endif
#ifdef MAKE_raise // to this thread, as glibc does
FN entry(I*a){int n=a[0];if(n==32||n==33)return -EINVAL_;return sys(234,sys(39,0,0,0,0),sys(186,0,0,0,0),n,0);}
#endif
// struct termios of glibc 2.42 and later, and the kernel's struct termios2.
struct Modes{unsigned in,out,control,local;B line,cc[32],pad[3];unsigned from,to;};
struct Kept{unsigned in,out,control,local;B line,cc[19];unsigned from,to;};
#define GetModes 0x802c542al
#define SetModes 0x402c542bl
#if defined(MAKE_get_modes)||defined(MAKE_set_modes)
// The control word holds a code for each speed, or 16 for one that has no code. Input 0 means as output.
static const unsigned speeds[32]={0,50,75,110,134,150,200,300,600,1200,1800,2400,4800,9600,19200,38400,
 -1u,57600,115200,230400,460800,500000,576000,921600,1000000,1152000,1500000,2000000,2500000,3000000,3500000,4000000};
static inline __attribute__((always_inline)) unsigned code(unsigned speed){
 unsigned j=0;while(j<32&&speeds[j]!=speed)j++;
 if(j>31)j=16;return (j&15)|(j&16)<<8;}
static __attribute__((noinline)) void agree(struct Kept*k){
 unsigned c=k->control,to=speeds[(c&15)|(c>>8&16)],from=speeds[(c>>16&15)|(c>>24&16)];
 if(to==-1u)to=k->to;
 if(from==-1u)from=k->from;
 if(!from)from=to;
 k->to=to;k->from=from;k->control=(c&0xeff0eff0)|code(to)|code(from)<<16;}
#endif
#ifdef MAKE_get_modes // tcgetattr(fd, modes)
FN entry(I*a){
 struct Kept k;struct Modes*m=(void*)a[0];I r=sys(16,(int)a[1],GetModes,(I)&k,0);if(r<0)return r;
 agree(&k);for(int j=0;j<15;j++)((unsigned volatile*)m)[j]=0;
 for(int j=0;j<9;j++)((unsigned volatile*)m)[j]=((unsigned*)&k)[j];
 m->from=k.from;m->to=k.to;return r;}
#endif
#ifdef MAKE_set_modes // tcsetattr(fd, when, modes)
FN entry(I*a){
 struct Kept k,was;struct Modes*m=(void*)a[0];int fd=a[2];if((unsigned)a[1]>2)return -EINVAL_;
 for(int j=0;j<9;j++)((unsigned volatile*)&k)[j]=((unsigned*)m)[j];
 k.from=m->from;k.to=m->to;agree(&k);if(k.from==k.to)k.control&=0xeff0ffff;
 I before=sys(16,fd,GetModes,(I)&was,0),r=sys(16,fd,SetModes+(int)a[1],(I)&k,0);if(r<0)return r;
 // The driver took nothing over, and what it left out is the size or the parity: an error.
 if(before||sys(16,fd,GetModes,(I)&k,0)||k.in!=was.in||k.out!=was.out||k.local!=was.local||k.line!=was.line||(k.control^was.control)&~0x1b0)return 0;
 unsigned want=m->control,other=k.control^want;return other&0x180||(want&0x30&&other&0x30)?-EINVAL_:0;}
#endif
#ifdef MAKE_raw_modes // cfmakeraw(modes)
FN entry(I*a){struct Modes*m=(void*)a[0];m->in&=~0x5ebu;m->out&=~1u;m->local&=~0x804bu;m->control=(m->control&~0x130u)|0x30;m->cc[5]=0;m->cc[6]=1;return 0;}
#endif
// struct ifaddrs, of which std reads next, flags and address: the rest stays 0. The list fills one mapping from its
// start, and the messages of the kernel come in at its end.
struct Face{struct Face*next;B*name;unsigned flags,index;B*at;B address[40];};
enum{Faces=64<<20,Buffer=1<<16};
#ifdef MAKE_faces_free
FN entry(I*a){if(a[0])sys(11,a[0],Faces,0,0);return 0;}
#endif
#ifdef MAKE_faces // getifaddrs(list)
struct Message{unsigned size;unsigned short type,flags;unsigned turn,from;};
static __attribute__((noinline)) I ask(int fd,B*base,struct Face**end,int what){
 struct{struct Message m;int family;} q={{20,what,0x301,what,0},0};
 I r=sys(1,fd,(I)&q,20,0);if(r<0)return r;
 struct Face*links=(void*)base,*link=links,*to=*end;
 for(;;){
  B*in=base+Faces-Buffer;I n;
  do n=sys(0,fd,(I)in,Buffer,0);while(n==-EINTR_);
  if(n<0)return n;
  for(I left=n;left>=16;){
   struct Message*m=(void*)in;I size=m->size;
   if(size<16||size>left)return -5; // EIO
   if(m->flags&16)return -11; // the list changed while the kernel wrote it: once more
   if(m->type==3){*end=to;return 0;} // glibc does not read the status behind it either
   if(m->type==2)return size>=36&&*(int*)(in+16)<0?*(int*)(in+16):-5;
   if(m->type==what-2){
    if((B*)(to+1)>base+Faces-Buffer)return -ENOMEM_;
    int packet=what==18;B*body=in+16;unsigned index=*(unsigned*)(body+4),family=packet?17:body[0];
    to->index=index;
    if(packet)to->flags=*(unsigned*)(body+8);
    else{ // addresses come in the order of their links
     struct Face*from=link;
     while(link->index!=index||link>=*end){link=link+1>=*end?links:link+1;if(link==from)return -11;}
     to->flags=link->flags;}
    for(B*p=body+(packet?16:8);p+4<=in+size;){
     unsigned bytes=*(unsigned short*)p,kind=*(unsigned short*)(p+2),data=bytes-4;
     if(bytes<4||p+bytes>in+size)break;
     // A link has its hardware address in 1. An address has its own in 2, and else in 1.
     if((kind==1&&!to->at)||(kind==2&&!packet)){
      int skip=packet?12:family==2?4:family==10?8:2;
      if(data<=40u-skip){
       B volatile*o=to->address;to->at=to->address;*(unsigned short volatile*)o=family;
       for(unsigned j=0;j<data;j++)o[skip+j]=p[4+j];
       if(packet){*(unsigned volatile*)(o+4)=index;*(unsigned short volatile*)(o+8)=*(unsigned short*)(body+2);o[11]=data;}
       if(family==10&&((p[4]==0xfe&&(p[5]&0xc0)==0x80)||(p[4]==0xff&&(p[5]&15)==2)))*(unsigned volatile*)(o+24)=index;}}
     p+=(bytes+3)&~3u;}
    to++;}
   size=(size+3)&~3l;in+=size;left-=size;}}}
FN entry(I*a){
 for(;;){
  I base=fresh(Faces);if((U)base>=-4095ul)return base;
  struct Face*end=(void*)base;
  I fd=sys(41,16,0x80003,0,0),r=fd;
  if(fd>=0){r=ask(fd,(B*)base,&end,18);if(!r)r=ask(fd,(B*)base,&end,22);sys(3,fd,0,0,0);}
  struct Face*list=(void*)base;
  if(!r)for(struct Face*f=list;f+1<end;f++)f->next=f+1;
  if(r||end==list)sys(11,base,Faces,0,0);
  if(r==-11)continue;
  if(!r)*(struct Face**)a[0]=end==list?0:list;
  return r;}}
#endif
#if defined(MAKE_spawn)||defined(MAKE_exec)
static inline __attribute__((always_inline)) int start(B*path,I argv,I envp){
 int e=-sys(59,(I)path,argv,envp,0);
#ifdef MAKE_exec // a file of no known format is a script, for execvpe but not for posix_spawnp
 if(e==8){
  U n=0;while(((I*)argv)[n])n++;
  I words[n>1?n+2:3];B shell[8];*(U volatile*)shell=0x0068732f6e69622ful; // /bin/sh
  words[0]=(I)shell;words[1]=(I)path;words[2]=0;
  for(U j=1;j<n;j++)((I volatile*)words)[j+1]=((I*)argv)[j];
  ((I volatile*)words)[n>1?n+1:2]=0;
  e=-sys(59,(I)shell,(I)words,envp,0);}
#endif
 return e;}
static __attribute__((noinline)) int run(B*file,I argv,I envp,char**environ){
 int slash=0,denied=0;U n=0;
 for(;file[n];n++)slash|=file[n]=='/';
 if(!n)return ENOENT_;
 if(slash)return start(file,argv,envp);
 if(n>255)return ENAMETOOLONG_;
 B usual[14],*path=0,buffer[4096+256];
 for(;*environ;environ++){B*e=(B*)*environ;if(e[0]=='P'&&e[1]=='A'&&e[2]=='T'&&e[3]=='H'&&e[4]=='='){path=e+5;break;}}
 if(!path){((U*)usual)[0]=0x73752f3a6e69622ful;*(unsigned*)(usual+8)=0x69622f72;*(unsigned short*)(usual+12)='n';path=usual;} // /bin:/usr/bin
 for(;;){
  U m=0;while(path[m]&&path[m]!=':'){if(m<4096)buffer[m]=path[m];m++;}
  if(m<4096){
   U k=m;if(m)buffer[k++]='/';
   for(U j=0;j<=n;j++)((B volatile*)buffer)[k+j]=file[j];
   int e=start(buffer,argv,envp);
   if(e==EACCES_)denied=1;
   else if(e!=ENOENT_&&e!=ESTALE_&&e!=ENOTDIR_&&e!=ENODEV_&&e!=ETIMEDOUT_)return e;}
  if(!path[m])return denied?EACCES_:ENOENT_;
  path+=m+1;}}
#endif
#ifdef MAKE_exec // execvpe(file, argv, envp), environ. PATH is that of this process, not of envp
FN entry(I*a,char**environ){return -run((B*)a[2],a[1],a[0],environ);}
#endif
#ifdef MAKE_spawn // (pid, path, actions or null, attributes or null, argv, envp), environ
struct Start{I*a;char**environ;U mask;volatile int error;};
static __attribute__((noinline)) I prepare(struct Start*s){
 struct Actions*todo=(void*)s->a[3];struct Attrs*at=(void*)s->a[2];int flags=at?at->flags:0;I r;
 // No handler of the parent may run here, since the memory is shared.
 for(int j=1;j<=64;j++){
  struct Kernel k;
  if(flags&SetDefaults&&at->defaults[0]>>(j-1)&1)k.handler=0;
  else{if(sys(13,j,0,(I)&k,8)<0||k.handler<=1)continue;k.handler=0;}
  k.flags=k.restorer=k.mask=0;sys(13,j,(I)&k,0,8);}
 if(flags&SetSession&&(r=sys(112,0,0,0,0))<0)return r;
 if(flags&SetGroup&&(r=sys(109,0,at->group,0,0))<0)return r;
 if(flags&ResetIds&&((r=sys(117,-1,sys(102,0,0,0,0),-1,0))<0||(r=sys(119,-1,sys(104,0,0,0,0),-1,0))<0))return r;
 if(todo&&todo->at)for(U j=0;j<todo->used;){
  struct Todo*t=(void*)(todo->at+j);U n=0;
  if(t->what==Dup){
   if(t->fd==t->flags){r=sys(72,t->fd,1,0,0);if(r>=0)r=sys(72,t->fd,2,r&~1,0);}
   else r=sys(33,t->flags,t->fd,0,0);
   if(r<0)return r;}
  else{
   B*path=(B*)(t+1);while(path[n++]);
   if(t->what==Chdir){if((r=sys(80,(I)path,0,0,0))<0)return r;}
   else{
    sys(3,t->fd,0,0,0);I fd=sys(2,(I)path,t->flags,t->mode,0);if(fd<0)return fd;
    if(fd!=t->fd){if((r=sys(33,fd,t->fd,0,0))<0)return r;sys(3,fd,0,0,0);}}}
  j+=(sizeof(struct Todo)+n+7)&-8ul;}
 sys(14,2,(I)(flags&SetMask?&at->mask[0]:&s->mask),0,8);
 return -run((B*)s->a[4],s->a[1],s->a[0],s->environ);}
static __attribute__((noreturn,noinline)) void child(struct Start*s){
 s->error=-prepare(s);for(;;)sys(231,127,0,0,0);}
FN entry(I*a,char**environ){
 struct Start s;U all=-1ul;B stack[12288]__attribute__((aligned(16)));I pid;
 s.a=a;s.environ=environ;s.error=0;
 sys(14,0,(I)&all,(I)&s.mask,8);
 register struct Start*own __asm__("r12")=&s;register void(*go)(struct Start*)__asm__("r13")=child;
 // vfork with a stack of its own: the parent goes on when the child has started its program or ended.
 __asm__ volatile("syscall; test %%rax,%%rax; jnz 1f; xor %%ebp,%%ebp; mov %%r12,%%rdi; call *%%r13; 1:"
  :"=a"(pid):"a"(56L),"D"(0x4111L),"S"(stack+sizeof stack),"d"(0L),"r"(own),"r"(go):"rcx","r11","memory");
 I error=pid<0?-pid:s.error;
 if(pid>0&&error)while(sys(61,pid,0,0,0)==-EINTR_);
 sys(14,2,(I)&s.mask,0,8);
 if(!error&&a[5])*(int*)a[5]=pid;
 return -error;}
#endif
'''
# name in C, name here, arguments
FUNCTIONS=[('posix_spawnp','spawn',6),('posix_spawn_file_actions_init','actions_init',1),
 ('posix_spawn_file_actions_destroy','actions_destroy',1),('posix_spawn_file_actions_addopen','actions_open',5),
 ('posix_spawn_file_actions_adddup2','actions_dup',3),('posix_spawnattr_init','attrs_init',1),
 ('posix_spawnattr_destroy','attrs_destroy',1),('posix_spawnattr_setflags','attrs_flags',2),
 ('posix_spawnattr_setpgroup','attrs_group',2),('posix_spawnattr_setsigmask','attrs_mask',2),
 ('posix_spawnattr_setsigdefault','attrs_defaults',2),('sigaction','action',3),('signal','handler',2),
 ('raise','raise',1),('tcgetattr','get_modes',2),('tcsetattr','set_modes',3),('cfmakeraw','raw_modes',1),
 ('getifaddrs','faces',1),('freeifaddrs','faces_free',1),('execvpe','exec',3)]
FLAGS='-Os -fPIC -fno-stack-protector -fno-stack-clash-protection -fcf-protection=none -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-ident -fno-builtin -ffreestanding -fno-tree-loop-distribute-patterns -mno-red-zone -mno-sse -mno-sse2 -Wall -Wno-misleading-indentation'.split()
ROOT=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
def compile_all():
    out=[]
    base=os.path.join(ROOT,'build');os.makedirs(base,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as d:
        src,ld=os.path.join(d,'p.c'),os.path.join(d,'p.ld')
        open(src,'w').write(C)
        open(ld,'w').write('ENTRY(entry)\nSECTIONS{. = 0; .text : {*(.text.entry) *(.text*) *(.rodata*)} .bad : {*(.data*) *(.bss*) *(.got*)}}\n')
        for c,name,n in FUNCTIONS:
            o,e,b=(os.path.join(d,name+x) for x in('.o','.elf','.bin'))
            subprocess.run(['gcc',*FLAGS,'-DMAKE_'+name,'-c',src,'-o',o],check=True)
            subprocess.run(['ld','-T',ld,o,'-o',e],check=True)
            if 'There are no relocations' not in subprocess.run(['readelf','-r',e],capture_output=True,text=True,check=True).stdout:sys.exit(name+' has relocations')
            if re.search(r' \.bad +\S+ +\S+ +\S+ +0*[1-9a-f]',subprocess.run(['readelf','-SW',e],capture_output=True,text=True,check=True).stdout):sys.exit(name+' has data')
            subprocess.run(['objcopy','-O','binary','-j','.text',e,b],check=True)
            out.append((c,name,n,open(b,'rb').read()))
    return out
def header(blobs):
    data=b''.join(b for *_,b in blobs);t=['#pragma once',
     '// Made by tools/gen_process.py, do not edit. gcc '+' '.join(x for x in FLAGS if x[:2]!='-W'),
     '// Each blob is a function (operand stack, environ) -> result, or -errno.',
     f'constexpr int ProcessCalls={len(blobs)};',
     'struct ProcessCall{short at,bytes,args;};',
     '__device__ const ProcessCall processCalls[ProcessCalls]={']
    at=0
    for c,name,n,b in blobs:t.append(f' {{{at},{len(b)},{n}}}, // {c}');at+=len(b)
    t+=['};',f'__device__ const unsigned char ProcessBlobs[{len(data)}]={{']
    t+=[' '+','.join(map(str,data[j:j+24]))+',' for j in range(0,len(data),24)]
    return '\n'.join(t+['};',''])
if __name__=='__main__':
    blobs=compile_all();text=header(blobs);path=os.path.join(ROOT,'src/x86_process.cuh')
    if '--check' in sys.argv:
        if not os.path.exists(path) or open(path).read()!=text:sys.exit('src/x86_process.cuh is not what tools/gen_process.py makes')
        print('src/x86_process.cuh is current')
    else:open(path,'w').write(text)
    for c,_,_,b in blobs:print(f'{len(b):5} {c}')
    if '--test' in sys.argv:
        sys.path.insert(0,os.path.join(ROOT,'tests'));import process_blobs;process_blobs.run({c:(n,b) for c,_,n,b in blobs})
