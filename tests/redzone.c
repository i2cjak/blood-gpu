// Runs a program one instruction at a time. After each, overwrites the 256 bytes that lie more than
// 128 below rsp, as a signal arriving there may. Prints steps and ends with the program's own status.
#define _GNU_SOURCE
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/ptrace.h>
#include <sys/uio.h>
#include <sys/user.h>
#include <sys/wait.h>
int main(int c,char**v){
 int plain=c>2&&!strcmp(v[1],"--plain");v+=plain;
 pid_t p=fork();
 if(!p){ptrace(PTRACE_TRACEME,0,0,0);execv(v[1],v+1);_exit(127);}
 char junk[256];memset(junk,0xa5,sizeof junk);long steps=0,wrote=0;int s,sig=0;
 waitpid(p,&s,0);
 while(!WIFEXITED(s)&&!WIFSIGNALED(s)){
  if(!plain){struct user_regs_struct r;ptrace(PTRACE_GETREGS,p,0,&r);
   struct iovec a={junk,sizeof junk},b={(void*)(r.rsp-128-sizeof junk),sizeof junk};
   if(process_vm_writev(p,&a,1,&b,1,0)==sizeof junk)wrote++;}
  if(ptrace(PTRACE_SINGLESTEP,p,0,sig)){perror("step");return 126;}
  steps++;waitpid(p,&s,0);
  sig=WIFSTOPPED(s)&&WSTOPSIG(s)!=SIGTRAP?WSTOPSIG(s):0;}
 fprintf(stderr,"%ld steps, %ld overwritten, %s %d\n",steps,wrote,WIFEXITED(s)?"exit":"signal",WIFEXITED(s)?WEXITSTATUS(s):WTERMSIG(s));
 return WIFEXITED(s)?WEXITSTATUS(s):128+WTERMSIG(s);}
