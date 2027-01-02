#pragma once
#include "x86_thread.cuh"

// This route is used only by libraries with explicit worker bindings.
// The scratch entry is zero for ordinary requests and otherwise entry ID + 1.
D bool threadBudget(Job&g,int i){
 int j=g.d[i].name;
 while(j>0&&g.k(j-1)=='.')j-=2;
 if(j<=0)return false;
 j--;
 while(j>0&&(g.eq(j-1,W("pub"))||g.eq(j-1,W("priv"))))j--;
 for(int k=attributesFrom(g,j);k<j;k++)if(g.eq(k,"budget"))return true;
 return false;
}
D bool scalarOp(Op u){
 switch(u.op){
 case Push:case Drop:case Load:case Store:case Ret:case Invoke:case Jump:case Zero:
 case Narrow:case Neg:case Not:case Check:case Dup:case HeapMark:case HeapReset:case HeapNop:
 case Eq:case Ne:case Le:case Ge:case '<':case '>':case '+':case '-':case '*':case '/':
 case '%':case '&':case '|':case '^':case '~':case Num::Shl:case Num::Shr:return true;
 default:return false;}
}
KERNEL void selectWorker(Job g,ReachList list,int*entry,int*queue,unsigned char*visited){
 if(g.r->error)return;
 int root=-1;
 bool unsupported=false;
 for(int k=0;k<*list.count;k++){
   int i=list.ids[k];
   visited[i]=0;
   if(!g.d[i].hasBody())continue;
   if(threadBudget(g,i))unsupported=true;
   Function&h=g.f[i];
   for(int j=0;j<h.no;j++){
     Op u=h.ir[j];
     if(u.op==Address&&u.val){
       if(root>=0&&root!=u.a)unsupported=true;
       root=u.a;
     }else if(!scalarOp(u)&&u.op!=Pack&&u.op!=Field&&u.op!=Fill&&u.op!=Index&&u.op!=Length&&u.op!=Copy)
       unsupported=true;
   }
 }
 if(root<0)return;
 if(unsupported||root>=g.base){g.error(5,g.n);return;}
 int n=1;
 queue[0]=root;visited[root]=1;
 for(int k=0;k<n;k++){
   int i=queue[k];Function&h=g.f[i];
   // Even a frame with every local spilled cannot skip a guard page.
   if(g.d[i].tag!=Fn||h.nl>256){g.error(5,g.n);return;}
   for(int j=0;j<h.no;j++){
     Op u=h.ir[j];
     if(!scalarOp(u)){g.error(5,g.n);return;}
     if(u.op==Invoke){
       if(unsigned(u.a)>=unsigned(g.base)||!(list.seen[u.a/32]&(1u<<(u.a%32)))){
         g.error(5,g.n);return;}
       if(!visited[u.a]){queue[n++]=u.a;visited[u.a]=1;}
     }
   }
 }
 *entry=root+1;
}

// Reserve exactly the normal measured spans. A threaded image replaces
// region instructions with padding so jump and return offsets never move.
D void threadNops(Writer&w,int first,int end){
 for(int j=first;j<end;j++)w.put(j,0x90);
}
// Where the startup code calls main, or -1. Its last instructions are call main, mov edi,eax, mov eax,231, syscall.
D int mainCall(Job&g){
 int start=g.f[g.r->entry].start,call=Header-1;
 while(call>=InitStub&&!g.out[call])call--;
 call-=13;
 if(call<InitStub||g.out[call]!=0xe8)return -1;
 for(int j=0;j<4;j++)if(g.out[call+1+j]!=((start-call-5)>>(8*j)&255))return -1;
 return call;}
KERNEL void finishWorker(Job g,ReachList list,int*entry,const unsigned char*visited){
 if(g.r->error||!*entry)return;
 int blob=g.r->bytes;
 int stub=blob+sizeof(threadCode);
 if(stub>g.room-32){g.error(8,g.n);return;}
 for(int k=0;k<*list.count;k++){
   int i=list.ids[k];if(!g.d[i].hasBody())continue;
   Function&h=g.f[i];Writer w{g.out+h.start,0};
   bool worker=visited[i];
   if(worker&&h.mark>0)threadNops(w,h.pc[0]-7,h.pc[0]);
   for(int j=0;j<h.no;j++){
     Op u=h.ir[j];int first=h.pc[j],end=h.pc[j+1];
     if(worker&&(u.op==HeapMark||u.op==HeapReset))threadNops(w,first,end);
     if(worker&&u.op==Ret&&h.mark>0){
       Writer size{nullptr,0};
       int len=regionEnd(size,h.mark);
       if(first+1+len>end){g.error(InvalidCodeOffset,g.n);return;}
       threadNops(w,first+1,first+1+len);
     }
     if(u.op==Address&&u.val){
       int target=blob+(u.val==ThreadStart?offset_spawn_thread:offset_await_thread);
       if(end-first!=8){g.error(InvalidCodeOffset,g.n);return;}
       w.n=first;w.byte(0xe8);w.word(target-h.start-first-5);w.byte(0x50);
       threadNops(w,w.n,end);
     }
   }
 }
 Writer w{g.out,blob};
 for(int j=0;j<int(sizeof(threadCode));j++)w.byte(threadCode[j]);
 // Startup calls this stub with the initial cursor in r15. Tail-call main
 // with the original return address after installing the main TLS base.
 w.byte(0xbf);w.word(Base+g.f[*entry-1].start);
 w.ins(0x4c89fe);w.byte(0xe8);w.word(blob+offset_init_thread-w.n-4);
 w.ins(0x85c0);w.require(0x74,HeapTrap);
 int mainStart=g.f[g.r->entry].start;
 w.byte(0xe9);w.word(mainStart-w.n-4);
 int end=w.n;
 int call=mainCall(g);
 if(call<0){g.error(InvalidCodeOffset,g.n);return;}
 w.patch(call+1,stub-call-5);
 for(int at=OverflowTrap;at<=EnsuresTrap;at+=at<ShiftTrap?64:80){
   if(g.out[at]!=0xb8||g.out[at+5]!=0xbf||g.out[at+10]!=0xbe||g.out[at+15]!=0xba){
     g.error(InvalidCodeOffset,g.n);return;}
   int length=g.out[at+16];
   w.n=at;w.byte(0xbf);w.word(Base+at+34);w.byte(0xbe);w.word(length);
   w.byte(0xe9);w.word(blob+offset_fatal_thread-w.n-4);
 }
 auto p=(Elf64_Phdr*)(g.out+sizeof(Elf64_Ehdr));
 p[0].p_filesz=p[0].p_memsz=end;
 p[1].p_vaddr-=4096;p[1].p_paddr-=4096;p[1].p_memsz+=4096;
 g.r->bytes=end;
}
