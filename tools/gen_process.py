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
#ifdef MAKE_exec_own // execv(path, argv), environ
FN entry(I*a,char**environ){return sys(59,a[1],a[0],(I)environ,0);}
#endif
#ifdef MAKE_load // getloadavg(list, count). glibc 2.43 takes the 65536ths of sysinfo, which have more digits than /proc/loadavg
FN entry(I*a){
 double*to=(void*)a[1];int most=a[0],j=0;U info[14];
 I r=sys(99,(I)info,0,0,0);if(r<0)return r;
 if(most>3)most=3;
 for(;j<most;j++){I v=info[1+j],by=65536;
  __asm__ volatile("cvtsi2sdq %1,%%xmm0; cvtsi2sdq %2,%%xmm1; divsd %%xmm1,%%xmm0; movsd %%xmm0,%0":"=m"(to[j]):"r"(v),"r"(by));}
 return j;}
#endif
#if defined(MAKE_resolve)||defined(MAKE_resolve_free)
// struct addrinfo and the address it points to. One mapping holds the whole list, and behind it the
// addresses while they are sorted.
struct Info{int flags,family,type,protocol;unsigned size,pad;B*at;U name;struct Info*next;B address[32];};
struct Found{U address[2],from[2];unsigned scope;int family,reached,order;};
enum{Most=2048,Infos=3*Most*sizeof(struct Info),Message=65536,Text=16384};
// What asking name servers needs. Its pages exist only once a name server is asked.
struct Work{B in[Message+8],got[2][Message],text[Text+8],ask[2][300];struct Found server[3];
 int servers,dots,seconds,tries,stream,size[2],bytes[2];B*search,*stop;};
enum{Working=Infos+Most*sizeof(struct Found),Resolved=Working+sizeof(struct Work)};
#endif
#ifdef MAKE_resolve_free
FN entry(I*a){if(a[0])sys(11,a[0],Resolved,0,0);return 0;}
#endif
#ifdef MAKE_resolve // getaddrinfo(node or null, service or null, hints, list) -> 0 or -EAI_, here without its sign
enum{BadFlags=1,NoName=2,Again=3,Fail=4,NoData=5,BadFamily=6,BadType=7,BadService=8,NoFamily=9,NoMemory=10,System=11};
enum{Passive=1,NumericHost=4,NumericService=1024,V4=2,V6=10};
static inline __attribute__((always_inline)) int lower(int c){return c>='A'&&c<='Z'?c+32:c;}
static inline __attribute__((always_inline)) int blank(int c){return c==' '||(c>=9&&c<=13);}
static inline __attribute__((always_inline)) int digit(int c){return c>='0'&&c<='9'?c-'0':c>='a'&&c<='f'?c-'a'+10:c>='A'&&c<='F'?c-'A'+10:99;}
static inline __attribute__((always_inline)) void put(struct Found*f,int family,U low,U high){
 f->address[0]=low;f->address[1]=high;f->scope=0;f->family=family;}
// An IPv4 address, in the order of the network. Loose is inet_aton: fewer parts, octal and hex. Else it is
// inet_pton: four decimal parts without a zero in front.
static __attribute__((noinline)) int four(B*p,int loose,unsigned*to){
 U parts[4];int n=0;
 for(;;){
  U v=0,base=10;int some=0;
  if(digit(*p)>9)return 0;
  if(loose&&*p=='0'){base=8;if((p[1]|32)=='x'&&digit(p[2])<16){base=16;p+=2;}}
  for(;digit(*p)<(int)base;p++){if(!loose&&some&&!v)return 0;v=v*base+digit(*p);some=1;if(v>0xffffffff)return 0;}
  parts[n++]=v;
  if(*p!='.')break;
  if(v>255||n==4)return 0;
  p++;}
 if(*p||(!loose&&n!=4)||parts[n-1]>0xffffffffu>>8*(n-1))return 0;
 unsigned v=parts[n-1];for(int j=0;j<n-1;j++)v|=(unsigned)parts[j]<<(24-8*j);
 *to=__builtin_bswap32(v);return 1;}
// An IPv6 address up to the end or a %, as inet_pton reads it.
static __attribute__((noinline)) int six(B*p,U*to){
 B out[16];int n=0,gap=-1;for(int j=0;j<16;j++)((B volatile*)out)[j]=0;
 if(*p==':'&&*++p!=':')return 0;
 for(;;){
  if(*p==':'){if(gap>=0)return 0;gap=n;p++;if(!*p||*p=='%')break;continue;}
  B*word=p;unsigned v=0;int k=0;
  for(;digit(*p)<16;p++){if(++k>4)return 0;v=v<<4|digit(*p);}
  if(*p=='.'){
   B text[16];int j=0;unsigned quad;
   for(;word[j]&&word[j]!='%';j++){if(j==15)return 0;text[j]=word[j];}
   text[j]=0;if(n>12||!four(text,0,&quad))return 0;
   *(unsigned*)(out+n)=quad;n+=4;break;}
  if(!k||n==16)return 0;
  out[n]=v>>8;out[n+1]=v;n+=2;
  if(!*p||*p=='%')break;
  if(*p++!=':'||!*p||*p=='%')return 0;}
 if(gap>=0){if(n==16)return 0;int move=n-gap;for(int j=1;j<=move;j++){out[16-j]=out[n-j];out[n-j]=0;}}
 else if(n!=16)return 0;
 to[0]=((U*)out)[0];to[1]=((U*)out)[1];return 1;}
static inline __attribute__((always_inline)) int near(B*a){return (a[0]==0xfe&&(a[1]&0xc0)==0x80)||(a[0]==0xff&&(a[1]&15)==2);}
// The zone behind a %: the name of an interface for an address of one link, or a number.
static __attribute__((noinline)) int zone(B*p,struct Found*f){
 B*at=(B*)f->address;
 if(near(at)||(at[0]==0xff&&(at[1]&15)==1)){
  U ask[5];int n=0;for(int j=0;j<5;j++)((U volatile*)ask)[j]=0;
  while(p[n]&&n<16){((B*)ask)[n]=p[n];n++;}
  if(n<16){
   I fd=sys(41,V4,0x80002,0,0);
   if(fd>=0){I r=sys(16,fd,0x8933,(I)ask,0);sys(3,fd,0,0,0);if(!r){f->scope=*(unsigned*)(ask+2);return 1;}}}}
 U v=0;if(!*p)return 0;
 for(;*p;p++){if(digit(*p)>9)return 0;v=v*10+digit(*p);if(v>0xffffffff)return 0;}
 f->scope=v;return 1;}
// An address of /etc/hosts for the family that was asked for. ::1 stands for 127.0.0.1 too.
static __attribute__((noinline)) int listed(B*p,int family,struct Found*f){
 unsigned quad;U a[2];
 if(four(p,0,&quad)){if(family==V6)return 0;put(f,V4,quad,0);return 1;}
 for(B*q=p;*q;q++)if(*q=='%')return 0;
 if(!six(p,a))return 0;
 if(family==V4){
  if(!a[0]&&(unsigned)a[1]==0xffff0000u)put(f,V4,a[1]>>32,0);
  else if(!a[0]&&a[1]==1ul<<56)put(f,V4,0x0100007f,0);
  else return 0;}
 else put(f,V6,a[0],a[1]);
 return 1;}
// The addresses of a name in /etc/hosts, of any length. -> how many, or -EAI_
static __attribute__((noinline)) int hosts(B*name,int family,struct Found*to){
 B path[16],in[4096],address[64];
 ((U volatile*)path)[0]=0x736f682f6374652ful;((U volatile*)path)[1]=0x7374; // /etc/hosts
 I fd=sys(2,(I)path,0x80000,0,0);
 if(fd<0)return fd==-ENOENT_||fd==-EACCES_||fd==-ENOTDIR_?0:-System;
 int count=0,word=0,length=0,same=1,hit=0,skip=0;I have=0,at=0;
 for(;;){
  int c='\n',end=0;
  if(at==have){
   do have=sys(0,fd,(I)in,4096,0);while(have==-EINTR_);
   at=0;if(have<0){count=-System;break;}
   end=!have;}
  if(!end)c=in[at++];
  if(c=='#')skip=1;
  if((skip&&c!='\n')||blank(c)||c=='#'){
   if(length){
    if(!word){if(length<64)address[length]=0;else skip=1;}
    else if(same&&!name[length])hit=1;
    word++;length=0;same=1;}
   if(c=='\n'){
    if(hit){
     if(count==Most){count=-NoMemory;break;}
     count+=listed(address,family,to+count);}
    word=hit=skip=0;
    if(end)break;}
   continue;}
  if(!word){if(length<63)address[length]=c;}
  else if(same&&lower(name[length])!=lower(c))same=0;
  length++;}
 sys(3,fd,0,0,0);return count;}
// localhost and every name below it are this machine, also when /etc/hosts does not list them.
static inline __attribute__((always_inline)) int local(B*name){
 B word[9];*(U volatile*)word=0x736f686c61636f6cul;word[8]='t';
 int n=0;while(name[n])n++;
 if(n&&name[n-1]=='.')n--;
 if(n<9||(n>9&&name[n-10]!='.'))return 0;
 for(int j=0;j<9;j++)if(lower(name[n-9+j])!=word[j])return 0;
 return 1;}
// The order of RFC 3484 with the table of glibc. What it takes from the interfaces is left out: addresses
// that are deprecated, of a home network or of a tunnel, and how long a prefix of IPv4 two share.
static __attribute__((noinline)) int scope(int family,U*at){
 B*a=(B*)at;
 if(family==V4)return a[0]==127||(a[0]==169&&a[1]==254)?2:14;
 if(a[0]==0xff)return a[1]&15;
 if(near(a)||(!at[0]&&at[1]==1ul<<56))return 2;
 return a[0]==0xfe&&(a[1]&0xc0)==0xc0?5:14;}
static __attribute__((noinline)) int label(int family,U*at){ // the label, and 16 times the precedence
 B*a=(B*)at;unsigned w=*(unsigned*)a;
 if(family==V4)return 4+16*10;
 if(!at[0]){
  if(at[1]==1ul<<56)return 0+16*50;
  if((unsigned)at[1]==0xffff0000u)return 4+16*10;
  if(!(unsigned)at[1])return 3+16*20;}
 if(a[0]==0x20&&a[1]==2)return 2+16*30;
 if(w==0x120)return 7+16*40; // 2001::/32
 if(a[0]==0xfe&&(a[1]&0xc0)==0xc0)return 5+16*40;
 if((a[0]&0xfe)==0xfc)return 6+16*40;
 return 1+16*40;}
static __attribute__((noinline)) int shared(struct Found*f){
 for(int j=0;j<2;j++){U x=__builtin_bswap64(f->address[j]^f->from[j]);if(x)return 64*j+__builtin_clzl(x);}
 return 128;}
static __attribute__((noinline)) int before(struct Found*a,struct Found*b){
 if(a->reached!=b->reached)return a->reached;
 int s=scope(a->family,a->address),t=scope(b->family,b->address),l=label(a->family,a->address),m=label(b->family,b->address);
 if(a->reached){
  int x=s==scope(a->family,a->from),y=t==scope(b->family,b->from);if(x!=y)return x;
  x=(l&15)==(label(a->family,a->from)&15);y=(m&15)==(label(b->family,b->from)&15);if(x!=y)return x;}
 if(l>>4!=m>>4)return l>>4>m>>4;
 if(s!=t)return s<t;
 if(a->reached&&a->family==V6&&b->family==V6){int x=shared(a),y=shared(b);if(x!=y)return x>y;}
 return a->order<b->order;}
static __attribute__((noinline)) unsigned address(struct Found*f,unsigned port,B*to){
 for(int j=0;j<4;j++)((U volatile*)to)[j]=0;
 *(unsigned short*)to=f->family;*(unsigned short*)(to+2)=port;
 if(f->family==V4){*(unsigned*)(to+4)=f->address[0];return 16;}
 *(U*)(to+8)=f->address[0];*(U*)(to+16)=f->address[1];*(unsigned*)(to+24)=f->scope;return 28;}
// Connecting a datagram socket sends nothing. It only shows which address of ours the kernel would use.
static inline __attribute__((always_inline)) void sort(struct Found*f,int n){
 for(int j=0;j<n;j++){
  U to[4],from[4];int size=32;f[j].order=j;f[j].reached=0;
  unsigned bytes=address(f+j,0,(B*)to);
  I fd=sys(41,f[j].family,0x80002,0,0);
  if(fd<0)continue;
  if(!sys(42,fd,(I)to,bytes,0)&&!sys(51,fd,(I)from,(I)&size,0)){
   f[j].reached=1;
   if(f[j].family==V4){f[j].from[0]=((unsigned*)from)[1];f[j].from[1]=0;}else{f[j].from[0]=from[1];f[j].from[1]=from[2];}}
  sys(3,fd,0,0,0);}
 for(int j=1;j<n;j++){
  struct Found one=f[j];int k=j;
  for(;k&&before(&one,f+k-1);k--)f[k]=f[k-1];
  f[k]=one;}}
// The name servers. tests/resolve_blobs.py makes a copy of this with another port; the header has 53.
#ifndef PORT
#define PORT 53
#endif
enum{Refused=100,Failing=101,Aliased=102}; // a server does not help, or has trouble: the next one may. An answer without an address
static __attribute__((noinline)) int starts(B*p,const U word,int n){for(int j=0;j<n;j++)if(p[j]!=(B)(word>>8*j))return 0;return 1;}
static __attribute__((noinline)) int number(B*p,int most){int v=0;for(;digit(*p)<10;p++){v=v*10+digit(*p);if(v>most)v=most;}return v;}
// /etc/resolv.conf: nameserver, search or domain of which the last one counts, and options.
static __attribute__((noinline)) int settings(struct Work*w){
 B path[24];U volatile*to=(U volatile*)path;to[0]=0x7365722f6374652ful;to[1]=0x6e6f632e766c6ful;path[15]='f';path[16]=0; // /etc/resolv.conf
 w->dots=1;w->seconds=5;w->tries=2;
 I fd=sys(2,(I)path,0x80000,0,0),n=0;
 if(fd<0){if(fd!=-ENOENT_&&fd!=-EACCES_&&fd!=-ENOTDIR_)return -System;}
 else{
  while(n<Text){I got=sys(0,fd,(I)w->text+n,Text-n,0);if(got==-EINTR_)continue;if(got<=0)break;n+=got;}
  sys(3,fd,0,0,0);}
 w->text[n]='\n';
 for(B*p=w->text,*end=p+n;p<end;p++){
  B*line=p;while(*p!='\n')p++;
  *p=0;
  #define WORD(text,n) (starts(line,text,n>8?8:n)&&(n<9||starts(line+8,0x7265ul,2))&&blank(line[n]))
  if(WORD(0x76726573656d616eul,10)){ // nameserver
   if(w->servers==3)continue;
   struct Found*f=w->server+w->servers;B*q=line+10;while(blank(*q))q++;
   B*e=q;while(*e&&!blank(*e)&&*e!=';'&&*e!='#')e++;
   *e=0;unsigned quad;U a[2];
   if(four(q,1,&quad)){put(f,V4,quad,0);w->servers++;}
   else if(six(q,a)){
    put(f,V6,a[0],a[1]);while(*q&&*q!='%')q++;
    if(!*q||zone(q+1,f))w->servers++;}}
  else if(WORD(0x686372616573ul,6)||WORD(0x6e69616d6f64ul,6)){ // search, domain
   B*q=line+6;while(blank(*q))q++;
   if(*q){w->search=q;
    if(line[0]=='d'){while(*q&&!blank(*q))q++;*q=0;}
    while(*q)q++;
    w->stop=q;}}
  else if(WORD(0x736e6f6974706ful,7))for(B*q=line+7;*q;){ // options
   while(blank(*q))q++;
   if(starts(q,0x3a73746f646eul,6))w->dots=number(q+6,15);
   else if(starts(q,0x3a74756f656d6974ul,8))w->seconds=number(q+8,30);
   else if(starts(q,0x7374706d65747461ul,8)&&q[8]==':')w->tries=number(q+9,5);
   else if(starts(q,0x63762d657375ul,6))w->stream=1;
   while(*q&&!blank(*q))q++;}}
 if(!w->servers){put(w->server,V4,0x0100007f,0);w->servers=1;}
 if(!w->search){ // the domain of this machine
  B*u=w->text+Text/2,*q=u+65;if(n<Text/2&&!sys(63,(I)u,0,0,0)){while(*q&&*q!='.')q++;if(*q){w->search=q+1;while(*q)q++;w->stop=q;}}}
 return 0;}
// A name as it is sent, with a domain behind it or without. -> its size, or 0 when it is no name.
static __attribute__((noinline)) int wire(B*name,B*domain,B*to){
 int n=0,head;
 for(int part=0;part<2;part++){
  B*p=part?domain:name;if(!p)break;
  while(*p&&!blank(*p)){
   head=n++;
   for(;*p&&!blank(*p)&&*p!='.';p++){if(n>253||*p=='\\')return 0;to[n++]=*p;}
   if(n-head<2||n-head>64)return 0;
   to[head]=n-head-1;if(*p=='.')p++;}}
 to[n++]=0;return n;}
// A name of a message, in full and in lower case. It may jump back in the message, but not for ever.
// -> where the next field is, or -1
static __attribute__((noinline)) int expand(B*m,int size,int at,B*to){
 int next=-1,n=0,jumps=0;
 for(;;){
  if(at>=size)return -1;
  int c=m[at];
  if(c>=0xc0){
   if(at+1>=size||++jumps>127)return -1;
   if(next<0)next=at+2;
   at=(c&63)<<8|m[at+1];continue;}
  if(c>63||n+c+1>255||at+c+1>size)return -1;
  to[n++]=c;at++;
  for(int j=0;j<c;j++)to[n++]=lower(m[at++]);
  if(!c)return next<0?at:next;}}
static __attribute__((noinline)) int equal(B*a,B*b){ // both end with an empty label
 for(;;){int n=*a;if(lower(*b)!=lower(n))return 0;if(!n)return 1;for(int j=0;j<=n;j++)if(lower(a[j])!=lower(b[j]))return 0;a+=n+1;b+=n+1;}}
static inline __attribute__((always_inline)) int two(B*p){return p[0]<<8|p[1];}
static inline __attribute__((always_inline)) I now(void){U t[2];sys(228,1,(I)t,0,0);return t[0]*1000+t[1]/1000000;}
// Which question a message answers, or -1 when it is none of ours.
static __attribute__((noinline)) int answers(struct Work*w,int size){
 B*m=w->in,name[256];
 if(size<12||!(m[2]&0x80)||m[2]&0x78||two(m+4)!=1)return -1;
 int at=expand(m,size,12,name);if(at<0||at+4>size)return -1;
 for(int k=0;k<2;k++){
  B*q=w->ask[k];int n=w->bytes[k];
  if(n&&two(q)==two(m)&&equal(name,q+12)&&*(unsigned*)(q+n-4)==*(unsigned*)(m+at))return k;}
 return -1;}
static __attribute__((noinline)) int ready(int fd,int what,I until){ // poll
 for(;;){
  struct{int fd;short want,got;} p={fd,what,0};I left=until-now();
  if(left<=0)return 0;
  I r=sys(7,(I)&p,1,left,0);if(r!=-EINTR_)return r>0;}}
static __attribute__((noinline)) I give(int fd,B*prefix,B*data,int size){ // sendmsg, without SIGPIPE
 U parts[4]={(U)prefix,2,(U)data,size},m[7];for(int j=0;j<7;j++)((U volatile*)m)[j]=0;
 m[2]=(U)(prefix?parts:parts+2);m[3]=prefix?2:1;return sys(46,fd,(I)m,0x4000,0);}
static __attribute__((noinline)) int reach(struct Found*server,int type){
 B to[32];unsigned bytes=address(server,__builtin_bswap16(PORT),to);
 I fd=sys(41,server->family,type|0x80800,0,0);if(fd<0)return -1;
 I r=sys(42,fd,(I)to,bytes,0);
 if(r<0&&r!=-115){sys(3,fd,0,0,0);return -1;} // EINPROGRESS
 return fd;}
static __attribute__((noinline)) void keep(struct Work*w,int k,int size){for(int j=0;j<size;j++)((B volatile*)w->got[k])[j]=w->in[j];w->size[k]=size;}
// One question over TCP. -> 1 when it was answered
static __attribute__((noinline)) int stream(struct Work*w,struct Found*server,int k,I until){
 int fd=reach(server,1),have=0,done=0;B size[2];if(fd<0)return 0;
 size[0]=w->bytes[k]>>8;size[1]=w->bytes[k];
 if(ready(fd,4,until)&&give(fd,size,w->ask[k],w->bytes[k])==w->bytes[k]+2)
  while(ready(fd,1,until)){
   // The size lies in front of the message, which starts at w->in.
   I r=have<2?sys(0,fd,(I)size+have,2-have,0):sys(0,fd,(I)w->in+have-2,two(size)+2-have,0);
   if(r==-EINTR_||r==-11)continue;
   if(r<=0)break;
   have+=r;
   if(have>=2&&have==two(size)+2){
    int code=w->in[3]&15;
    if(answers(w,have-2)==k){done=code==2?Failing:code==4||code==5?Refused:1;if(done==1)keep(w,k,have-2);}
    break;}}
 sys(3,fd,0,0,0);return done;}
// Asks one server what is still open. -> Refused or Failing when it cannot help
static __attribute__((noinline)) int datagrams(struct Work*w,struct Found*server,I until){
 int fd=reach(server,2),open=0,refused=0;if(fd<0)return 0;
 for(int k=0;k<2;k++)if(w->bytes[k]&&!w->size[k]){if(give(fd,0,w->ask[k],w->bytes[k])<0)goto out;open|=1<<k;}
 while(open&&ready(fd,1,until)){
  I r=sys(0,fd,(I)w->in,Message-1,0);
  if(r==-EINTR_||r==-11)continue;
  if(r<0)break; // nobody listens there
  int k=answers(w,r),code=w->in[3]&15;if(k<0||!(open>>k&1))continue;
  open&=~(1<<k);
  if(code==2)refused=Failing; // SERVFAIL
  else if(code==4||code==5)refused=Refused; // NOTIMP, REFUSED
  else if(w->in[2]&2){int r=stream(w,server,k,until);if(r>1)refused=r;} // cut off: once more over TCP
  else keep(w,k,r);}
out:sys(3,fd,0,0,0);return refused;}
// The addresses in an answer, behind the aliases that lead to them. -> how many there are now, or -EAI_
static __attribute__((noinline)) int gather(struct Work*w,int k,struct Found*f,int count){
 B*m=w->got[k],want[256],owner[256];int size=w->size[k],code=m[3]&15,type=k?28:1,at=expand(m,size,12,want)+4,had=count;
 if(code)return code==3?-NoName:-Fail;
 for(int left=two(m+6);left;left--){
  at=expand(m,size,at,owner);if(at<0||at+10>size)return -Fail;
  int kind=two(m+at),class=two(m+at+2),bytes=two(m+at+8);at+=10;
  if(at+bytes>size)return -Fail;
  if(class==1&&equal(owner,want)){
   if(kind==5){if(expand(m,size,at,want)!=at+bytes)return -Fail;}
   else if(kind==type){
    if(bytes!=(k?16:4))return -Fail;
    if(count==Most)return -NoMemory;
    if(k)put(f+count,V6,((U*)(m+at))[0],((U*)(m+at))[1]);else put(f+count,V4,*(unsigned*)(m+at),0);
    count++;}}
  at+=bytes;}
 return count>had?count:two(m+6)?-Aliased:-NoData;}
static __attribute__((noinline)) int query(struct Work*w,B*name,B*domain,int family,struct Found*f){
 unsigned id;int refused=0,count=0,worst=0;
 while(sys(318,(I)&id,4,0,0)==-EINTR_);
 if((id&0xffff)==id>>16)id^=1;
 for(int k=0;k<2;k++){
  w->size[k]=w->bytes[k]=0;if(family==(k?V4:V6))continue;
  B*q=w->ask[k];for(int j=0;j<12;j++)((B volatile*)q)[j]=0;
  q[0]=id>>16*k;q[1]=id>>(16*k+8);q[2]=1;q[5]=1; // recursion desired, one question
  int n=wire(name,domain,q+12);if(!n)return -NoName;
  q+=12+n;q[0]=0;q[1]=k?28:1;q[2]=0;q[3]=1;w->bytes[k]=n+16;}
 #define OPEN ((w->bytes[0]&&!w->size[0])||(w->bytes[1]&&!w->size[1]))
 for(int turn=0;turn<w->tries&&OPEN;turn++)for(int j=0;j<w->servers&&OPEN;j++){
  int seconds=w->seconds<<turn;if(turn)seconds/=w->servers;
  if(seconds<1)seconds=1;
  if(w->stream){for(int k=0;k<2;k++)if(w->bytes[k]&&!w->size[k]){int r=stream(w,w->server+j,k,now()+seconds*1000);if(r>1)refused=r;}}
  else{int r=datagrams(w,w->server+j,now()+seconds*1000);if(r)refused=r;}}
 for(int k=0;k<2;k++)if(w->size[k]){
  int n=gather(w,k,f,count);
  if(n>=0)count=n;else if(worst!=-Fail&&worst!=-NoMemory&&(n==-Fail||n==-NoMemory||n<worst))worst=n;}
 if(count)return count;
 if(OPEN)return refused?-refused:-Again;
 return worst;}
// The name as it is when it has enough dots, then in each domain of the list, then as it is. An answer
// with any record ends this. So does silence, where glibc goes on waiting for each domain.
static __attribute__((noinline)) int servers(struct Work*w,B*name,int family,struct Found*f){
 int r=settings(w),dots=0,end=0,first=0,empty=0,failing=0,root=0;if(r)return r;
 #define ON (r==-NoName||r==-NoData||r==-Failing)
 for(B*p=name;*p;p++){end=*p=='.';dots+=end;}
 if(dots>=w->dots||end){
  r=first=query(w,name,0,family,f);
  if(r>0||end||!(ON||r==-Refused))goto out;
  empty=r==-NoData;}
 if(w->search)for(B*p=w->search;p<w->stop;){
  while(blank(*p))p++;
  if(!*p)break;
  int bare=p[0]=='.'&&(!p[1]||blank(p[1]));root|=bare;
  r=query(w,name,bare?0:p,family,f);
  if(r>0||!(ON||r==-Refused))goto out;
  empty|=r==-NoData;failing|=r==-Failing||r==-Refused;
  if(r==-Refused)break;
  while(*p&&!blank(*p))p++;}
 if(first)r=first;
 else if(!root){r=query(w,name,0,family,f);if(r>0)return r;}
 if(r==-NoName){if(empty)r=-NoData;else if(failing)r=-Again;}
out:return r==-Aliased?-NoData:r<=-Refused?-Again:r;}
static __attribute__((noinline)) int find(struct Work*w,B*name,int flags,int family,struct Found*f){
 if(!name){
  int n=0;
  if(family!=V4)put(f+n++,V6,0,flags&Passive?0:1ul<<56);
  if(family!=V6)put(f+n++,V4,flags&Passive?0:0x0100007f,0);
  return n;}
 unsigned quad;U a[2];
 if(four(name,1,&quad)){put(f,V4,quad,0);return family==V6?-NoFamily:1;}
 if(six(name,a)){
  put(f,V6,a[0],a[1]);
  if(family==V4){if(a[0]||(unsigned)a[1]!=0xffff0000u)return -NoFamily;put(f,V4,a[1]>>32,0);}
  B*p=name;while(*p&&*p!='%')p++;
  return *p&&!zone(p+1,f)?-NoName:1;}
 if(flags&NumericHost||!*name)return -NoName;
 int n=hosts(name,family,f);
 if(!n&&local(name))return find(w,0,0,family,f);
 return n?n:servers(w,name,family,f);}
FN entry(I*a){
 B*name=(B*)a[3],*service=(B*)a[2];int*hints=(int*)a[1];
 int flags=0,family=0,type=0,protocol=0;unsigned port=0; // without hints glibc also says V4MAPPED and ADDRCONFIG in the result
 if(hints){flags=hints[0];family=hints[1];type=hints[2];protocol=hints[3];}
 if(name&&name[0]=='*'&&!name[1])name=0;
 if(service&&service[0]=='*'&&!service[1])service=0;
 if(!name&&!service)return NoName;
 if(flags&~(Passive|NumericHost|NumericService))return BadFlags;
 if(family&&family!=V4&&family!=V6)return BadFamily;
 if(service){ // a name of /etc/services is not looked up
  U v=0;B*p=service;
  for(;digit(*p)<10;p++){v=v*10+digit(*p);if(v>0xffffffff)v=0xffffffff;}
  if(*p)return flags&NumericService?NoName:BadService;
  port=__builtin_bswap16((unsigned short)v);}
 // TCP, UDP and raw, of which a protocol or type in the hints takes the first that fits.
 int kinds=0,first=0;
 if(!type&&!protocol)kinds=3;
 else{
  for(;first<3;first++)if((!type||type==first+1)&&(!protocol||first==2||protocol==(first?17:6)))break;
  if(first==3)return BadType;
  if(first==2&&service)return BadService;
  kinds=1;}
 I base=fresh(Resolved);if((U)base>=-4095ul)return NoMemory;
 struct Found*f=(void*)(base+Infos);struct Info*to=(void*)base;
 int n=find((void*)(base+Working),name,flags,family,f);
 if(n<0){sys(11,base,Resolved,0,0);return -n;}
 if(n>1)sort(f,n);
 for(int j=0;j<n;j++)for(int k=first;k<first+kinds;k++){
  to->flags=hints?flags:40;to->family=f[j].family;to->type=k+1;to->protocol=k==2?protocol:k?17:6;
  to->at=to->address;to->size=address(f+j,port,to->address);
  to->next=j==n-1&&k==first+kinds-1?0:to+1;to++;}
 *(I*)a[0]=base;return 0;}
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
#if defined(MAKE_thread)||defined(MAKE_join)||defined(MAKE_notify)
// A thread has its own copy of the runtime page and of the first heap words, which generated code reaches through fs:
// with the addresses of the main thread. So the base of fs is how far that copy lies from them, and 0 in the main thread.
// See ThreadSlots in src/abi.cuh. A pthread_t is the address of the thread block, in the middle of that page.
enum{Page=0x0ffff000,Slots=512,Back=17<<20};
enum{BackHeap=254,Delta=249,Tid=248,Alive=247,Result=246,Fresh=245,Limit=244,Entry=243,Argument=242,Map=241,Used=204,Left=203};
#define OWN(at) ({U v_;__asm__ volatile("mov %%fs:%c1,%0":"=r"(v_):"i"(Page+8*(at)));v_;})
#define THREAD(t) ((U volatile*)((t)-2048))
#endif
#ifdef MAKE_thread // pthread_create(thread, attributes or null, start, argument)
FN entry(I*a){
 if(a[2])return -EINVAL_;
 I stack=8<<20,all=stack+3*4096,size=1l<<30,heap;
 I map=fresh(all);if((U)map>=-4095ul)return -11;
 while((U)(heap=fresh(size))>=-4095ul&&(size>>=1)>=64l<<20);
 if((U)heap>=-4095ul||sys(10,map,4096,0,0)){sys(11,map,all,0,0);if((U)heap<-4095ul)sys(11,heap,size,0,0);return -11;}
 I top=map+4096+stack;U volatile*own=(void*)top;
 own[5]=own[15]=-1ul;own[9]=OWN(9);own[10]=OWN(10);own[16]=OWN(16);
 own[Slots]=OWN(Slots);own[Slots+1]=heap+size;
 own[Delta]=top-Page;own[BackHeap]=heap;own[Fresh]=heap+Back;own[Limit]=heap+size;
 own[Entry]=a[1];own[Argument]=a[0];own[Map]=map;own[Alive]=1;
 if(!OWN(Tid)){I id=sys(186,0,0,0,0);__asm__ volatile("mov %0,%%fs:%c1"::"r"(id),"i"(Page+8*Tid):"memory");}
 *(U volatile*)a[3]=top+2048;
 register I alive __asm__("r10")=(I)(own+Alive);register I base __asm__("r8")=top-Page;I r;
 __asm__ volatile("syscall; test %%rax,%%rax; jnz 1f; xor %%ebp,%%ebp; mov %%fs:%c[arg],%%rdi; call *%%fs:%c[entry];"
  "mov %%rax,%%fs:%c[result]; xor %%edi,%%edi; mov $60,%%eax; syscall; 1:"
  :"=a"(r):"a"(56L),"D"(0x3d0f00L),"S"(top),"d"(own+Tid),"r"(alive),"r"(base),
  [arg]"i"(Page+8*Argument),[entry]"i"(Page+8*Entry),[result]"i"(Page+8*Result):"rcx","r11","memory");
 if(r<0){sys(11,map,all,0,0);sys(11,heap,size,0,0);return -11;}
 return 0;}
#endif
#ifdef MAKE_join // pthread_join(thread, result or null)
// What the thread left on its heap stays, as a constant may lie there. The rest goes back: all above the last address in
// use, and the part for callbacks (signal handlers) when the thread's function was the only one that ran.
FN entry(I*a){
 U volatile*t=THREAD(a[1]);int alive;
 if((U)a[1]==OWN(Delta)+Page+2048)return -35;
 while((alive=*(int volatile*)(t+Alive)))sys(202,(I)(t+Alive),0,alive,0);
 if(a[0])*(U volatile*)a[0]=t[Result];
 U heap=t[BackHeap],own=heap+Back,end=t[Fresh]?own:t[Used];
 if(end>=own){ // else its function never returned, as after a plain exit call
  end=(end+4095)&-4096ul;if(end<t[Limit])sys(11,end,t[Limit]-end,0,0);
  if(t[Left]<2)sys(11,heap,Back,0,0);}
 sys(11,t[Map],(8<<20)+3*4096,0,0);return 0;}
#endif
#ifdef MAKE_notify // pthread_kill(thread, signal). One that has ended but was not joined gets nothing, as in glibc
FN entry(I*a){
 I id=(int)THREAD(a[1])[Tid];if(!id)id=sys(186,0,0,0,0); // the main thread, before it started any
 I r=sys(234,sys(39,0,0,0,0),id,a[0],0);return r==-3?0:r;}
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
 ('getifaddrs','faces',1),('freeifaddrs','faces_free',1),('execvpe','exec',3),
 ('execv','exec_own',2),('getloadavg','load',2),
 ('getaddrinfo','resolve',4),('freeaddrinfo','resolve_free',1),
 ('pthread_create','thread',4),('pthread_join','join',2),('pthread_kill','notify',2)]
FLAGS='-Os -fPIC -fno-stack-protector -fno-stack-clash-protection -fcf-protection=none -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-ident -fno-builtin -ffreestanding -fno-tree-loop-distribute-patterns -mno-red-zone -mno-sse -mno-sse2 -Wall -Wno-misleading-indentation'.split()
ROOT=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
def compile_all(only=None,more=()):
    out=[]
    base=os.path.join(ROOT,'build');os.makedirs(base,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as d:
        src,ld=os.path.join(d,'p.c'),os.path.join(d,'p.ld')
        open(src,'w').write(C)
        open(ld,'w').write('ENTRY(entry)\nSECTIONS{. = 0; .text : {*(.text.entry) *(.text*) *(.rodata*)} .bad : {*(.data*) *(.bss*) *(.got*)}}\n')
        for c,name,n in FUNCTIONS:
            if only and c!=only:continue
            o,e,b=(os.path.join(d,name+x) for x in('.o','.elf','.bin'))
            subprocess.run(['gcc',*FLAGS,*more,'-DMAKE_'+name,'-c',src,'-o',o],check=True)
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
        sys.path.insert(0,os.path.join(ROOT,'tests'));import process_blobs,resolve_blobs;all={c:(n,b) for c,_,n,b in blobs}
        resolve_blobs.run(all,lambda port:compile_all('getaddrinfo',[f'-DPORT={port}'])[0][3]);process_blobs.run(all)
