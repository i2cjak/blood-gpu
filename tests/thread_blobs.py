#!/usr/bin/env python3
"""Runs pthread_create, pthread_join and pthread_kill of tools/gen_process.py on this host, in a static program without
libc, whose runtime page lies where that of a compiled program does. Start it with: python3 tests/thread_blobs.py"""
import os,subprocess,sys,tempfile
ROOT=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0,os.path.join(ROOT,'tools'))
import gen_process
C=r'''
typedef long I;typedef unsigned long U;
static I sys(I n,I a,I b,I c,I d){register I r10 __asm__("r10")=d;I r;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c),"r"(r10):"rcx","r11","memory");return r;}
static I map(I at,I n){register I r8 __asm__("r8")=-1;register I r9 __asm__("r9")=0;register I r10 __asm__("r10")=at?0x32:0x22;I r;
 __asm__ volatile("syscall":"=a"(r):"a"(9L),"D"(at),"S"(n),"d"(3L),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");return r;}
#define AT(slot) (0x0ffff000+8*(slot))
#define OWN(slot) ({U v_;__asm__ volatile("mov %%fs:%c1,%0":"=r"(v_):"i"(AT(slot)));v_;})
#define PUT(slot,v) __asm__ volatile("mov %0,%%fs:%c1"::"r"((U)(v)),"i"(AT(slot)):"memory")
typedef I Blob(I*,void*);
extern Blob create,join,notify;
static int line;static void fail(void){char t[6]={'0'+line/1000,'0'+line/100%10,'0'+line/10%10,'0'+line%10,'\n',0};sys(1,2,(I)t,5,0);sys(231,1,0,0,0);}
#define OK(x) do{line=__LINE__;if(!(x))fail();}while(0)
static I make(U*t,void*start,U arg,I attr){I a[4]={arg,(I)start,attr,(I)t};return create(a,0);}
static I wait(U t,U*r){I a[2]={(I)r,t};return join(a,0);}
static I kill(U t,I s){I a[2]={s,t};return notify(a,0);}
static volatile int hits,tid,go;
static void handler(int s){tid=sys(186,0,0,0,0);hits++;}
static void restorer(void);__asm__("restorer: mov $15,%eax; syscall");
static U add(U x){if(((U)__builtin_frame_address(0)&15))return 1;return x+1;}
static U own(U x){ // its own limit, state, block and heap
 if(OWN(5)!=~0ul||OWN(15)!=~0ul||OWN(9)!=77||OWN(512)!=88||OWN(514)||OWN(0))return 1;
 U heap=OWN(245),end=OWN(244);if(OWN(513)!=end||heap!=OWN(254)+(17<<20))return 2;
 *(U volatile*)heap=x;*(U volatile*)(end-8)=x;PUT(0,x);PUT(255,x);
 return OWN(249)+0x0ffff800;}
static U nap(U x){while(!go)sys(24,0,0,0,0);return x;}
static U poke(U main){go=1;return kill(main,10)?0:sys(186,0,0,0,0);}
static U deep(U n){volatile char a[1024];a[0]=n;return n?deep(n-1)+(a[0]-(char)n):5;}
static U nest(U x){U t,r;if(make(&t,add,x,0)||wait(t,&r))return 0;return r;}
static U use(U x){ // as generated code does: the heap of a thread, what it used and who left
 U heap=OWN(245);PUT(245,0);*(U volatile*)heap=x;*(U volatile*)(heap+x)=x+1;PUT(204,heap+x+8);PUT(203,x>>20);return heap;}
static I there(U at){unsigned char v;return !sys(27,at,4096,(I)&v,0);}
enum{MiB=1<<20,Back=17<<20};
int main_(void){
 U t,u,r=9;OK(map(0x0ffff000,8192)==0x0ffff000);*(U*)AT(9)=77;*(U*)AT(512)=88;
 U self=0x0ffff800;
 struct{void*h;U flags;void*re;U mask;}act={handler,0x04000000,restorer,0};OK(!sys(13,10,(I)&act,0,8));
 OK(!kill(self,10)&&hits==1);OK(kill(self,99)==-22);OK(!kill(self,0));
 OK(!make(&t,add,41,0)&&!wait(t,&r)&&r==42);OK(wait(self,0)==-35);OK(make(&t,add,1,8)==-22);
 OK(!make(&t,own,5,0)&&!wait(t,&r)&&r==t);OK(!OWN(0)&&!OWN(255));
 OK(!make(&t,poke,self,0)&&!wait(t,&r)&&r&&hits==2&&tid==sys(186,0,0,0,0)&&(int)r!=tid);
 go=0;OK(!make(&t,nap,3,0)&&!make(&u,nap,4,0)&&t!=u);OK(!kill(t,10));while(hits<3)sys(24,0,0,0,0);OK(tid!=sys(186,0,0,0,0));
 go=1;OK(!wait(u,&r)&&r==4);OK(!wait(t,&r)&&r==3);
 OK(!make(&t,add,1,0));for(int j=0;j<200000;j++)__asm__("pause");OK(!kill(t,0));OK(!wait(t,0));
 OK(!make(&t,deep,6000,0)&&!wait(t,&r)&&r==5);OK(!make(&t,nest,6,0)&&!wait(t,&r)&&r==7);
 for(U j=0;j<2000;j++)OK(!make(&t,add,j,0)&&!wait(t,&r)&&r==j+1);
 // What a thread used stays, the rest goes back, and so does the part for callbacks unless one ran.
 OK(!make(&t,use,MiB,0)&&!wait(t,&r)&&*(U*)r==MiB&&*(U*)(r+MiB)==MiB+1);OK(there(r+MiB)&&!there(r+MiB+4096)&&!there(r-Back)&&!there(r-4096));
 OK(!make(&t,use,2*MiB,0)&&!wait(t,&r)&&*(U*)(r+2*MiB)==2*MiB+1);OK(!there(r+2*MiB+4096)&&there(r-Back)&&there(r-4096));
 // So threads in turn go on under a limit, and many at once do not.
 U limit[2]={4ul<<30,4ul<<30},all[256];OK(!sys(160,9,(I)limit,0,0));I left=0;go=0;
 for(U j=0;j<2000;j++)OK(!make(&t,add,j,0)&&!wait(t,&r)&&r==j+1);
 while(left<256&&!(r=make(&all[left],nap,left,0)))left++;OK(r==(U)-11&&left>3);go=1;
 while(left--)OK(!wait(all[left],&r)&&r==left);OK(!make(&t,add,1,0)&&!wait(t,0));
 return 0;}
void _start(void){__asm__ volatile("and $-16,%rsp; call main_; mov %eax,%edi; mov $231,%eax; syscall");}
'''
def main():
    blobs={c:b for c,_,_,b in gen_process.compile_all()}
    with tempfile.TemporaryDirectory(dir=os.path.join(ROOT,'build')) as d:
        text=C
        for name,c in('create','pthread_create'),('join','pthread_join'),('notify','pthread_kill'):
            text+='__asm__(".globl %s; %s: .byte %s");\n'%(name,name,','.join(map(str,blobs[c])))
        open(d+'/t.c','w').write(text)
        subprocess.run(['gcc','-O1','-w','-static','-nostdlib','-fno-stack-protector','-fcf-protection=none','-fno-builtin','-mno-sse','-Wl,-z,noexecstack',d+'/t.c','-o',d+'/t'],check=True)
        for _ in range(5):
            r=subprocess.run([d+'/t'],capture_output=True,timeout=60)
            if r.returncode or r.stderr:sys.exit(f'thread_blobs: exit {r.returncode}, line {r.stderr.decode()}')
    print('thread_blobs: 5 runs, each with about 4000 threads')
if __name__=='__main__':main()
