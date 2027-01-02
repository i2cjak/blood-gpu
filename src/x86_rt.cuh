#pragma once
#include "rt_ops.cuh"
#include "x86_linux.cuh"
#include "x86_region.cuh"

// Blood stdlib/runtime x86-64 codegen primitives (RtOp = 740).
// Bridges Blood's heap string [u64 len, bytes...] and error ABI (rdx) with Linux syscalls.
// Every emitter produces identical byte length in measure (buf==nullptr) and publish modes.

template<class W> D __forceinline__ void rtStrToCstr(W&w){
 // [rsp]=s -> [rsp]=cstr (NUL-terminated copy on bump heap r15)
 w.byte(0x5e);                   // pop rsi (s)
 w.ins(0x488b0e);                // mov rcx, [rsi]
 w.ins(0x4883c608);              // add rsi, 8
 w.ins(0x4c89ff);                // mov rdi, r15
 w.ins(0x4157);                  // push r15 (result cstr)
 w.ins(0x4d8d7c0f01);            // lea r15, [r15 + rcx + 1]
 w.bump();
 w.ins(0xf3a4);                  // rep movsb
 w.ins(0xc60700);                // mov byte [rdi], 0
}

template<class W> D __forceinline__ void rtText(W&w,const char*text){
 int len=0;while(text[len])len++;
 w.quad(len);for(int j=0;j<len;j++)w.byte(text[j]);
}

// mov qword [rdi+at], value
template<class W> D __forceinline__ void rtField(W&w,int at,unsigned value){w.ins(0x48c747);w.byte(at);w.word(value);}

// Error records are {3, declaration, error value, type name}, as Lower::wrap builds them.
template<class W> D __forceinline__ void rtIoError(W&w,unsigned decl){
 // One block holds the kind {2, tag, code}, the error {2, kind, path} and the record.
 w.ins(0x5e584885c0);w.ins(0x0f84);int fine=w.n;w.word(0); // pop rsi; pop rax; test rax, rax; jz
 w.ins(0xf7d8);w.ins(0x4c89ff);  // neg eax; mov rdi, r15
 w.ins(0x4983c750);w.bump();     // add r15, 80
 rtField(w,0,2);w.ins(0x48894710); // mov [rdi+16], rax
 w.ins(0x4883fe01);w.ins(0x770d);// cmp rsi, 1; ja over the next 13 bytes
 w.ins(0xc1e604);w.ins(0x488d15);int paths=w.n;w.word(0);w.ins(0x4801d6); // rsi = paths + 16*rsi
 rtField(w,24,2);w.ins(0x48897f20);w.ins(0x48897728); // mov [rdi+32], rdi; mov [rdi+40], rsi
 w.byte(0xb9);w.word(6);w.ins(0x83f86e);w.ins(0x7502b108); // Other, but TimedOut for ETIMEDOUT
 w.ins(0x83f827);w.ins(0x770b);  // cmp eax, 39; ja over the next 11 bytes
 w.ins(0x488d15);int kinds=w.n;w.word(0);w.ins(0x0fb60c02); // movzx ecx, byte [kinds+rax]
 w.ins(0x48894f08);              // mov [rdi+8], rcx
 rtField(w,48,3);rtField(w,56,decl);
 w.ins(0x488d5718);w.ins(0x48895740); // lea rdx, [rdi+24]; mov [rdi+64], rdx
 w.ins(0x488d15);int name=w.n;w.word(0);w.ins(0x48895748); // mov [rdi+72], name
 w.ins(0x488d4730);w.byte(0x50); // push rdi+48
 w.ins(0xeb02);w.patch(fine,w.n-fine-4);w.ins(0x6a00);
 w.byte(0xeb);int over=w.n;w.byte(0);
 w.patch(paths,w.n-paths-4);rtText(w,"<stdout>");rtText(w,"<stderr>");
 w.patch(kinds,w.n-kinds-4);
 // std.sys.IoKind by errno, from 0 to ENOTEMPTY.
 const char*tag="gmaggggggggl" "gbgggcggdefggggggggg" "jggggggh";
 for(int j=0;j<40;j++)w.byte(tag[j]-'a');
 w.patch(name,w.n-name-4);rtText(w,"std.sys.IoError");
 w.put(over,w.n-over-1);
}

template<class W> D __forceinline__ void rtUtf8(W&w,unsigned decl){
 auto jump=[&](unsigned op){w.byte(op);w.byte(0);return w.n-1;};
 auto here=[&](int at){w.put(at,w.n-at-1);};
 auto back=[&](unsigned op,int to){w.byte(op);w.byte(to-w.n-1);};
 w.ins(0x584885c0);w.ins(0x0f85);int failed=w.n;w.word(0); // pop rax; test rax, rax; jnz: reading failed
 w.ins(0x488b3424);w.ins(0x488b3e);w.ins(0x4883c608); // rsi = [rsp]; rdi = length; rsi = bytes
 w.ins(0x4801f7);w.ins(0x4989f0);                // rdi = end; r8 = start
 int next=w.n;w.ins(0x4839fe);int good=jump(0x74); // cmp rsi, rdi; je
 w.ins(0x0fb606);w.ins(0x84c0);int multi=jump(0x78); // movzx eax, byte [rsi]; test al, al; js
 w.ins(0x48ffc6);back(0xeb,next);
 here(multi);
 w.byte(0xba);w.word(0xbf80);                    // dl..dh: range of the next byte
 w.ins(0x3cc2);int bad1=jump(0x72);w.ins(0x3cf4);int bad2=jump(0x77);
 w.byte(0xb9);w.word(1);                         // ecx: bytes still to come
 w.ins(0x3ce0);int two=jump(0x72);w.ins(0x7502b2a0); // cmp al, e0; jb; jne; mov dl, a0
 w.ins(0x3ced7502b69f);w.ins(0xffc1);            // cmp al, ed; jne; mov dh, 9f; inc ecx
 w.ins(0x3cf0);int three=jump(0x72);w.ins(0x7502b290);
 w.ins(0x3cf47502b68f);w.ins(0xffc1);
 here(two);here(three);
 int more=w.n;w.ins(0x48ffc6);w.ins(0x4839fe);int bad3=jump(0x74); // inc rsi; cmp rsi, rdi; je
 w.ins(0x8a06);w.ins(0x38d0);int bad4=jump(0x72);w.ins(0x38f0);int bad5=jump(0x77);
 w.byte(0xba);w.word(0xbf80);w.ins(0xffc9);back(0x75,more);
 w.ins(0x48ffc6);back(0xeb,next);
 here(good);w.ins(0x31c0);int done=jump(0xeb);   // xor eax, eax
 here(bad1);here(bad2);here(bad3);here(bad4);here(bad5);
 // The error {1, at} and the record.
 w.ins(0x4c29c6);w.ins(0x4c89ff);w.ins(0x4983c730);w.bump(); // rsi -= start; rdi = r15; r15 += 48
 rtField(w,0,1);w.ins(0x48897708);rtField(w,16,3);rtField(w,24,decl);w.ins(0x48897f20);
 w.ins(0x488d15);int name=w.n;w.word(0);w.ins(0x48895728);w.ins(0x488d4710); // rax = rdi+16
 int over=jump(0xeb);
 w.patch(name,w.n-name-4);rtText(w,"std.Malformed");
 here(over);here(done);w.patch(failed,w.n-failed-4);w.byte(0x50);
}

template<class W> D __forceinline__ void rtStrFromCstr(W&w){
 // [rsp]=cstr -> [rsp]=str (or 0 if cstr==0)
 w.byte(0x5e);                   // pop rsi (cstr)
 w.ins(0x4885f6);                // test rsi, rsi
 w.byte(0x74);int nullOut=w.n;w.byte(0);
 w.ins(0x31c9);                  // xor ecx, ecx
 int lenLoop=w.n;
 w.ins(0x803c0e00);              // cmp byte [rsi+rcx], 0
 w.byte(0x74);int lenDone=w.n;w.byte(0);
 w.ins(0x48ffc1);                // inc rcx
 w.byte(0xeb);w.byte(lenLoop-w.n-1);
 w.put(lenDone,w.n-lenDone-1);
 w.ins(0x4c89ff);                // mov rdi, r15
 w.ins(0x4889c8);                // mov rax, rcx
 w.ins(0x4d8d7c0f08);            // lea r15, [r15 + rcx + 8]
 w.bump();
 w.ins(0x4889fa);                // mov rdx, rdi (save result)
 w.ins(0x48ab);                  // stosq
 w.ins(0xf3a4);                  // rep movsb
 w.ins(0x4889d6);                // mov rsi, rdx
 w.put(nullOut,w.n-nullOut-1);
 w.byte(0x56);                   // push rsi
}

template<class W> D __forceinline__ void rtReadAllFd(W&w){
 // [rsp]=fd -> [rsp]=str (rdx=0 on ok, -errno on fail)
 w.ins(0x4159);                  // pop r9 (fd)
 w.ins(0x4d89f8);                // mov r8, r15 (str start)
 w.ins(0x4983c708);              // add r15, 8
 w.bump();
 w.ins(0x4531d2);                // xor r10d, r10d (total_len=0)
 int loop=w.n;
 w.ins(0x4981c7);w.word(4096);   // add r15, 4096
 w.bump();
 w.ins(0x498db7);w.word(0xfffff000u); // lea rsi, [r15 - 4096]
 w.ins(0x4c89cf);                // mov rdi, r9 (fd)
 w.byte(0xba);w.word(4096);      // mov edx, 4096
 w.ins(0x31c0);                  // xor eax, eax (SYS_read=0)
 w.ins(0x0f05);                  // syscall
 w.ins(0x4981ef);w.word(4096);   // sub r15, 4096
 w.ins(0x4885c0);                // test rax, rax
 w.byte(0x78);int err=w.n;w.byte(0);
 w.byte(0x74);int eof=w.n;w.byte(0);
 w.ins(0x4901c7);                // add r15, rax
 w.ins(0x4901c2);                // add r10, rax
 w.byte(0xeb);w.byte(loop-w.n-1);
 w.put(eof,w.n-eof-1);
 w.ins(0x4d8910);                // mov [r8], r10
 w.ins(0x31d2);                  // xor edx, edx
 w.ins(0x4150);                  // push r8
 w.byte(0xeb);int done=w.n;w.byte(0);
 w.put(err,w.n-err-1);
 w.ins(0x4889c2);                // mov rdx, rax (-errno)
 w.ins(0x6a00);                  // push 0
 w.put(done,w.n-done-1);
}

// Keep runtime-indexed instruction tables out of every worker's stack.
static __device__ __constant__ int rt_pushes[6]={0x57,0x56,0x52,0x51,0x4150,0x4151}; // rdi, rsi, rdx, rcx, r8, r9
static __device__ __constant__ int rt_loads[6]={0x488b7c,0x488b74,0x488b54,0x488b4c,0x4c8b44,0x4c8b4c}; // mov rdi, rsi, rdx, rcx, r8, r9 from [..]
static __device__ __constant__ int rt_pops[6]={0x5f,0x5e,0x5a,0x415a,0x4158,0x4159}; // rdi, rsi, rdx, r10, r8, r9
static __device__ __constant__ U rt_wide[4]={0x0fb607,0x0fb707,0x8b07,0x488b07},rt_sign[4]={0x480fbe07,0x480fbf07,0x486307,0x488b07};
static __device__ __constant__ U rt_store[4]={0x8807,0x668907,0x8907,0x488907};
// pop rax; for 84 open /sys/devices/system/cpu/online, read at most 4095 bytes, close it, and add up
// its ranges, as in 0-3,8; push the count, or -1. The path lies behind a call, which pushes its address.
__device__ const unsigned char OnlineCpus[]={
  0x58,0x48,0x83,0xf8,0x54,0x0f,0x85,0xb8,0x00,0x00,0x00,0xe8,0x1f,0x00,0x00,0x00,0x2f,0x73,0x79,0x73,
  0x2f,0x64,0x65,0x76,0x69,0x63,0x65,0x73,0x2f,0x73,0x79,0x73,0x74,0x65,0x6d,0x2f,0x63,0x70,0x75,0x2f,
  0x6f,0x6e,0x6c,0x69,0x6e,0x65,0x00,0x5f,0x31,0xf6,0xb8,0x02,0x00,0x00,0x00,0x0f,0x05,0x85,0xc0,0x0f,
  0x88,0x82,0x00,0x00,0x00,0x41,0x89,0xc0,0x89,0xc7,0x48,0x81,0xec,0x00,0x10,0x00,0x00,0x48,0x89,0xe6,
  0xba,0xff,0x0f,0x00,0x00,0x31,0xc0,0x0f,0x05,0x49,0x89,0xc1,0x44,0x89,0xc7,0xb8,0x03,0x00,0x00,0x00,
  0x0f,0x05,0x45,0x31,0xd2,0x4d,0x85,0xc9,0x7e,0x46,0x42,0xc6,0x04,0x0c,0x00,0x48,0x89,0xe6,0x41,0x83,
  0xc8,0xff,0x31,0xd2,0x0f,0xb6,0x06,0x48,0xff,0xc6,0x83,0xe8,0x30,0x83,0xf8,0x09,0x77,0x07,0x6b,0xd2,
  0x0a,0x01,0xc2,0xeb,0xeb,0x83,0xf8,0xfd,0x75,0x05,0x41,0x89,0xd0,0xeb,0xdf,0x41,0x83,0xf8,0xff,0x44,
  0x0f,0x44,0xc2,0x44,0x29,0xc2,0x45,0x8d,0x54,0x12,0x01,0x41,0x83,0xc8,0xff,0x83,0xf8,0xfc,0x74,0xc6,
  0x48,0x81,0xc4,0x00,0x10,0x00,0x00,0x4c,0x89,0xd0,0x48,0x85,0xc0,0x75,0x04,0x48,0x83,0xc8,0xff,0x50};
// The system calls after which the kernel, or a child, still uses an address it got. In order: clone, prctl, arch_prctl,
// io_submit, set_tid_address, set_robust_list, vmsplice, rseq, io_uring_register, clone3.
static __device__ __constant__ int KeptCalls[10]={56,157,158,209,218,273,278,334,427,435};
// The number is in eax and the arguments are in their registers. Raises the floor of the heap for a call that keeps an
// address, so that the release after it, and any other, leaves the copies alone. That is one of KeptCalls, one newer
// than the calls known here, a send with MSG_ZEROCOPY, and an ioctl that is not of a terminal: a driver may do anything.
template<class W> D __noinline__ int keptCall(W w){
 auto jump=[&](int code){w.byte(code);w.byte(0);return w.n;};
 auto here=[&](int from){w.put(from-1,w.n-from);};
 int keep[11];
 w.byte(0x3d);w.word(463);keep[10]=jump(0x73);  // cmp eax, 463; jae pin
 for(int j=0;j<10;j++){w.byte(0x3d);w.word(KeptCalls[j]);keep[j]=jump(0x74);} // cmp eax, number; je pin
 int rest=jump(0xeb);
 for(int j:keep)here(j);
 int pin=w.n;regionPin(w);int pinned=jump(0xeb); // pin: mov [floor], r15; jmp done
 auto back=[&]{w.byte(0x75);w.byte(pin-w.n-1);}; // jne pin
 here(rest);
 w.ins(0x83f810);int other=jump(0x75);          // cmp eax, 16; jne other
 w.ins(0x89f1);w.ins(0x80fd54);back();          // mov ecx, esi (the request); cmp ch, 'T'; jne pin
 int tty=jump(0xeb);here(other);                // jmp done
 w.ins(0x89d1);w.ins(0x83f82e);int message=jump(0x74); // mov ecx, edx (the flags of sendmsg); cmp eax, 46; je flags
 w.ins(0x4489d1);w.ins(0x83f82c);int plain=jump(0x74); // mov ecx, r10d (of sendto and sendmmsg); cmp eax, 44; je flags
 w.byte(0x3d);w.word(307);int none=jump(0x75);  // cmp eax, 307; jne done
 here(message);here(plain);
 w.ins(0xf7c1);w.word(0x4000000);back();        // flags: test ecx, MSG_ZEROCOPY; jne pin
 here(pinned);here(tty);here(none);return w.n;}
template<class W> D __noinline__ int emitRt(W w,int kind,U val){
 switch(kind){
 case RtStrEq:
 case RtStrNe:{
  w.ins(0x5f5e);                 // pop rdi (b), pop rsi (a)
  w.ins(0x488b0e);               // mov rcx, [rsi]
  w.ins(0x31c0);                 // xor eax, eax
  w.ins(0x483b0f);               // cmp rcx, [rdi]
  w.byte(0x75);int done=w.n;w.byte(0);
  w.ins(0x4883c608);             // add rsi, 8
  w.ins(0x4883c708);             // add rdi, 8
  w.ins(0x4885c9);               // test rcx, rcx (sets ZF=1 if len==0)
  w.ins(0xf3a6);                 // repe cmpsb
  w.ins(0x0f94c0);               // sete al
  w.put(done,w.n-done-1);
  if(kind==RtStrNe)w.ins(0x83f001); // xor eax, 1
  w.byte(0x50);break;}           // push rax

 case RtStrByte:
  w.ins(0x5958);                 // pop rcx (idx), pop rax (s)
  w.ins(0x483b08);               // cmp rcx, [rax]
  w.require(0x72,BoundsTrap);    // jb ok
  w.ins(0x0fb6440808);           // movzx eax, byte [rax+rcx+8]
  w.byte(0x50);break;            // push rax

 case RtStrSlice:
  w.ins(0x5a595e);               // pop rdx (hi), pop rcx (lo), pop rsi (s)
  w.ins(0x4839d1);w.require(0x76,BoundsTrap); // cmp rcx, rdx; jbe
  w.ins(0x483b16);w.require(0x76,BoundsTrap); // cmp rdx, [rsi]; jbe
  for(int end=0;end<2;end++){    // UTF-8 char-boundary check at lo (rcx) and hi (rdx)
   w.ins(end?0x483b16:0x483b0e); // cmp rdx/rcx, [rsi]
   w.byte(0x74);int ok=w.n;w.byte(0); // je ok
   w.ins(end?0x0fb6441608ull:0x0fb6440e08ull); // movzx eax, byte [rsi+rdx/rcx+8]
   w.ins(0x24c03c80);w.require(0x75,BoundsTrap); // and al, 0xc0; cmp al, 0x80; jne
   w.put(ok,w.n-ok-1);
  }
  w.ins(0x488d740e08);           // lea rsi, [rsi+rcx+8]
  w.ins(0x4829ca);               // sub rdx, rcx (new len)
  w.ins(0x4889d1);               // mov rcx, rdx
  w.ins(0x4889d0);               // mov rax, rdx
  w.ins(0x4c89ff);               // mov rdi, r15
  w.ins(0x4157);                 // push r15
  w.ins(0x4d8d7c1708);           // lea r15, [r15+rdx+8]
  w.bump();
  w.ins(0x48abf3a4);break;       // stosq; rep movsb

 case RtStrStartsWith:
 case RtStrEndsWith:{
  w.ins(0x5f5e);                 // pop rdi (pat), pop rsi (s)
  w.ins(0x488b0f);               // mov rcx, [rdi] (pat.len)
  w.ins(0x488b16);               // mov rdx, [rsi] (s.len)
  w.ins(0x31c0);                 // xor eax, eax
  w.ins(0x4839d1);               // cmp rcx, rdx
  w.byte(0x77);int done=w.n;w.byte(0); // ja done
  w.ins(0x4883c608);             // add rsi, 8
  if(kind==RtStrEndsWith){
   w.ins(0x4829ca);              // sub rdx, rcx
   w.ins(0x4801d6);              // add rsi, rdx
  }
  w.ins(0x4883c708);             // add rdi, 8
  w.ins(0x4885c9);               // test rcx, rcx
  w.ins(0xf3a6);                 // repe cmpsb
  w.ins(0x0f94c0);               // sete al
  w.put(done,w.n-done-1);
  w.byte(0x50);break;}

 case RtStrFromCstr: rtStrFromCstr(w); break;
 case RtStrToCstr:   rtStrToCstr(w);   break;

 case RtWriteErr:{
  w.ins(0x5e488b164883c608);     // pop rsi; mov rdx,[rsi]; add rsi,8
  int loop=w.n;
  w.ins(0x4885d274);int done=w.n;w.byte(0);
  w.byte(0xb8);w.word(1);        // SYS_write
  w.byte(0xbf);w.word(2);        // fd=2 (stderr)
  w.ins(0x0f054885c0);           // syscall; test rax, rax
  w.ins(0x7f05);w.ins(0x4889c2eb08); // jg on; mov rdx, rax; jmp to the end of the loop
  w.ins(0x4801c64829c2eb);w.byte(loop-w.n-1);
  w.put(done,w.n-done-1);
  w.ins(0x6a00);break;}

 case RtReadAllFd: rtReadAllFd(w); break;

case RtIoError: rtIoError(w,val); break;
case RtUtf8: rtUtf8(w,val); break;

 case RtFsReadText:{
  rtStrToCstr(w);                // [rsp] = cstr path
  w.byte(0x5e);                  // pop rsi (path)
  w.byte(0xbf);w.word(0xffffff9cu); // mov edi, AT_FDCWD (-100)
  w.ins(0x31d2);                 // xor edx, edx (O_RDONLY)
  w.ins(0x4531d2);               // xor r10d, r10d
  w.byte(0xb8);w.word(257);      // SYS_openat
  w.ins(0x0f05);                 // syscall
  w.ins(0x4885c0);               // test rax, rax
  w.ins(0x0f88);int openErr=w.n;w.word(0); // js rel32 across I/O and close
  w.ins(0x5050);                 // push rax (for close); push rax (for rtReadAllFd)
  rtReadAllFd(w);                // [rsp]=str, [rsp+8]=fd, rdx=err
  w.ins(0x4158);                 // pop r8 (str)
  w.byte(0x5f);                  // pop rdi (fd)
  w.ins(0x4989d1);               // mov r9, rdx (save err)
  w.byte(0xb8);w.word(3);        // SYS_close
  w.ins(0x0f05);                 // syscall
  w.ins(0x4c89ca);               // mov rdx, r9
  w.ins(0x4150);                 // push r8
  w.byte(0xeb);int done=w.n;w.byte(0);
  w.patch(openErr,w.n-openErr-4);
  w.ins(0x4889c2);               // mov rdx, rax (-errno)
  w.ins(0x6a00);                 // push 0
  w.put(done,w.n-done-1);break;}

 case RtFsWrite:{
  w.ins(0x4158);                 // pop r8 (data str)
  rtStrToCstr(w);                // [rsp] = cstr path
  w.byte(0x5e);                  // pop rsi (path)
  w.byte(0xbf);w.word(0xffffff9cu); // AT_FDCWD (-100)
  w.byte(0xba);w.word(0x241);    // O_WRONLY|O_CREAT|O_TRUNC
  w.ins(0x41ba);w.word(0644);    // mode 0644
  w.byte(0xb8);w.word(257);      // SYS_openat
  w.ins(0x0f05);                 // syscall
  w.ins(0x4885c0);               // test rax, rax
  w.ins(0x0f88);int openErr=w.n;w.word(0); // js rel32 across I/O and close
  w.ins(0x4989c1);               // mov r9, rax (fd)
  w.ins(0x4c89c6);               // mov rsi, r8 (data str)
  w.ins(0x488b16);               // mov rdx, [rsi] (len)
  w.ins(0x4883c608);             // add rsi, 8
  int wloop=w.n;
  w.ins(0x4885d2);               // test rdx, rdx
  w.byte(0x74);int wok=w.n;w.byte(0);
  w.ins(0x4c89cf);               // mov rdi, r9 (fd)
  w.byte(0xb8);w.word(1);        // SYS_write
  w.ins(0x0f05);                 // syscall
  w.ins(0x4885c0);               // test rax, rax
  w.byte(0x78);int werr=w.n;w.byte(0);
  w.ins(0x4801c6);               // add rsi, rax
  w.ins(0x4829c2);               // sub rdx, rax
  w.byte(0xeb);w.byte(wloop-w.n-1);
  w.put(wok,w.n-wok-1);
  w.ins(0x4531d2);               // xor r10d, r10d (err=0)
  w.byte(0xeb);int doclose=w.n;w.byte(0);
  w.put(werr,w.n-werr-1);
  w.ins(0x4989c2);               // mov r10, rax (-errno)
  w.put(doclose,w.n-doclose-1);
  w.ins(0x4c89cf);               // mov rdi, r9 (fd)
  w.byte(0xb8);w.word(3);        // SYS_close
  w.ins(0x0f05);                 // syscall
  w.ins(0x4c89d2);               // mov rdx, r10
  w.ins(0x6a00);                 // push 0
  w.byte(0xeb);int done=w.n;w.byte(0);
  w.patch(openErr,w.n-openErr-4);
  w.ins(0x4889c2);               // mov rdx, rax (-errno)
  w.ins(0x6a00);                 // push 0
  w.put(done,w.n-done-1);break;}

 case RtFsExists:
  rtStrToCstr(w);                // [rsp] = cstr path
  w.byte(0x5e);                  // pop rsi (path)
  w.byte(0xbf);w.word(0xffffff9cu); // AT_FDCWD (-100)
  w.ins(0x31d2);                 // F_OK = 0
  w.ins(0x4531d2);               // flags = 0
  w.byte(0xb8);w.word(269);      // SYS_faccessat
  w.ins(0x0f05);                 // syscall
  w.ins(0x4885c0);               // test rax, rax
  w.ins(0x0f94c0);               // sete al
  w.ins(0x0fb6c0);               // movzx eax, al
  w.byte(0x50);break;            // push rax

 case RtAuxValue:{
  // The Linux startup stack has the auxiliary vector immediately after
  // the terminating envp pointer. Scan its full-width key/value pairs.
  emitLinux(w,LinuxEnvp,0);
  w.ins(0x5e5f);                   // pop rsi (envp), pop rdi (key)
  int env=w.n;
  w.ins(0x48ad4885c075);w.byte(env-w.n-1); // lodsq; test rax,rax; jnz env
  int next=w.n;
  w.ins(0x48ad4885c074);int end=w.n;w.byte(0); // AT_NULL returns zero
  w.ins(0x4839f848ad75);w.byte(next-w.n-1); // cmp rax,rdi; lodsq; jne next
  w.put(end,w.n-end-1);
  // Linux x86-64 glibc 2.43 publishes HWCAP_X86_64 (bit 1) for AT_HWCAP,
  // unlike the kernel's raw CPUID word. Other keys use the original value.
  w.ins(0x4883ff107505);w.byte(0xb8);w.word(2);
  w.byte(0x50);break;}
 case RtSyscall:{
  for(int j=int(val>>32&15)-1;j>=0;j--)w.ins(rt_pops[j]);
  if(unsigned(val)==0xffffffffu)w.byte(0x58);           // pop rax
  else{w.byte(0xb8);w.word(unsigned(val));}             // mov eax, number
  if(val&SyscallAsks)w.n=keptCall(w);
  w.ins(0x0f05);w.byte(0x50);break;}                    // syscall; push rax
 case RtProcess:{
  // The routine lies in front of its only call: the operation of an extern service is one function.
  ProcessCall c=processCalls[val];
  w.byte(0xe9);w.word(c.bytes);  // jmp over it
  int at=w.n;for(int j=0;j<c.bytes;j++)w.byte(ProcessBlobs[c.at+j]);
  w.ins(0x4889e7);               // mov rdi, rsp (the arguments, the last one first)
  w.fixed(0x488b3425,RtBss+8*16); // mov rsi, [STATE_ENVIRON]
  w.ins(0x554889e5);w.ins(0x4883e4f0);  // push rbp; mov rbp, rsp; and rsp, -16
  w.byte(0xe8);w.word(at-w.n-4);
  w.ins(0x4889ec5d);             // mov rsp, rbp; pop rbp
  w.ins(0x4883c4);w.byte(8*c.args);w.byte(0x50);break;} // add rsp, 8*args; push rax
 case RtCBack:{
  // C keeps its values in rbx, rbp and r12 to r15 over a call.
  if(val<6)w.ins(rt_pushes[val]);
  else if((val&255)==9){ // C that Blood called calls back. A frame of its own with val>>8 locals, and the heap of that call
   w.ins(0x5553415441554156);w.ins(0x4157);w.fixed(0xff3425,Floor); // push the six; push [floor]
   w.ins(0x4889e5);w.ins(0x4881ec);w.word((40+8*int(val>>8)+15)&~15);  // mov rbp, rsp; sub rsp, frame
   w.fixed(0x4c8b3c25,CallHeap);}               // mov r15, [CallHeap]
  else if(val==10){
   w.ins(0x5866480f6ec0);w.ins(0x4889ec);             // pop rax; movq xmm0, rax; mov rsp, rbp
   w.fixed(0x8f0425,Floor);                     // pop [floor]
   w.ins(0x415f415e415d415c);w.ins(0x5b5dc3);}        // pop the six; ret
  else if(val>=24){w.ins(0x660f7e);w.byte(0xc0+8*int(val-24));w.byte(0x50);} // movd eax, xmm; push rax
  else if(val>=16){w.ins(0x66480f7e);w.byte(0xc0+8*int(val-16));w.byte(0x50);} // movq rax, xmm; push rax
  else if(val==6){
   w.ins(0x5553415441554156);w.ins(0x4157);
   w.fixed(0xff3425,Heap+8);w.fixed(0xff3425,Floor); // push [limit]; push [floor]
   backEnter(w);}
  else if(val==7)backLeave(w,false);
  else{
   w.fixed(0x48833c25,BackHeap,1);w.byte(0);w.byte(0x75);int done=w.n;w.byte(0); // cmp qword [BackHeap], 0; jne done
   w.fixed(0x488b0425,Heap+8);w.ins(0x482d);w.word(BackBytes); // rax = [limit] - BackBytes
   w.fixed(0x48890425,BackHeap);w.fixed(0x48890425,Heap+8);
   w.bump();w.put(done,w.n-done-1);}                  // a trap when the heap is full
  break;}
 case RtAffinity:
  w.ins(0x5a5e5f);               // pop rdx (mask), pop rsi (bytes), pop rdi (pid)
  w.byte(0xb8);w.word(204);      // SYS_sched_getaffinity
  w.ins(0x0f05);                 // syscall: the bytes written, or -errno
  w.ins(0x4885c0780e);           // test rax,rax; js out
  w.ins(0x4889f14829c1);         // mov rcx,rsi; sub rcx,rax
  w.ins(0x488d3c02);             // lea rdi,[rdx+rax]
  w.ins(0x31c0f3aa);             // xor eax,eax; rep stosb
  w.byte(0x50);break;            // out: push rax
 case RtOnlineCpus:
  for(unsigned char b:OnlineCpus)w.byte(b);
  break;
 case RtCallC:{
  if(val>>24&1){ // C code of the package. Bits 8 to 23 mark the floats, 25 and 26 an f64 and an f32 result
   int n=val&255,ints=0,floats=0;
   for(int j=0;j<n;j++){
    int at=8*(n-1-j);
    if(val>>(8+j)&1){w.ins(0xf20f10);w.byte(0x44+8*floats++);w.byte(0x24);w.byte(at);} // movsd xmm, [rsp+at]
    else{w.ins(rt_loads[ints++]);w.byte(0x24);w.byte(at);}}   // mov reg, [rsp+at]
   w.ins(0x488b4424);w.byte(8*n);w.ins(0x4c8d5424);w.byte(8*n+8); // mov rax, [rsp+8n]; lea r10, [rsp+8n+8]
   w.ins(0x4883e4f0);w.ins(0x4152);                   // and rsp, -16; push r10
   w.fixed(0xff3425,CallHeap);w.fixed(0x4c893c25,CallHeap); // push [CallHeap]; mov [CallHeap], r15
   w.ins(0xffd0);                                     // call rax
   w.fixed(0x8f0425,CallHeap);w.byte(0x5c);     // pop [CallHeap]; pop rsp
   if(val>>25&1)w.ins(0x66480f7ec0);else if(val>>26&1)w.ins(0x660f7ec0); // movq rax, xmm0; movd eax, xmm0
   w.byte(0x50);break;}
  // The last argument is on top. Keep the stack words at r11 while popping
  // the six register arguments and address. Build the call frame below them.
  static_assert(MaxCWords<=16,"the words must stay in the red zone, and their offsets in 8 bits");
  int stack=val>6?int(val)-6:0;
  if(stack){w.ins(0x4989e3);w.ins(0x4883c4);w.byte(stack*8);} // mov r11,rsp; add rsp,bytes
  for(int j=int(val)-stack-1;j>=0;j--)w.ins(j==3?0x59:rt_pops[j]); // C uses rcx for argument four
  // A signal may overwrite what lies more than 128 bytes below rsp. The stack words reach exactly
  // that far here, so the address is read, not popped.
  if(stack){w.ins(0x488b0424);w.ins(0x4c8d542408);w.ins(0x4c89dc);} // mov rax,[rsp]; lea r10,[rsp+8]; mov rsp,r11
  else{w.ins(0x58);w.ins(0x4989e2);} // pop rax; mov r10,rsp (end of operands)
  w.ins(0x4883e4f0);             // and rsp, -16
  if(!(stack&1))w.ins(0x4152);   // padding so saved rsp + arguments occupy an even word count
  w.ins(0x4152);                 // push r10
  for(int j=0;j<stack;j++){w.ins(0x41ff73);w.byte(8*j);} // push [r11+8*j], last through seventh
  w.ins(0xffd0);                 // call rax
  if(stack){w.ins(0x4883c4);w.byte(stack*8);}
  w.ins(0x5c50);break;}          // pop rsp; push rax
 case RtBytesBack:
  w.ins(0x5e5f);                 // pop rsi (bytes), pop rdi (slice)
  w.ins(0x488b4f08);             // mov rcx, [rdi+8] (length)
  w.ins(0x488b3f);               // mov rdi, [rdi] (words)
  w.ins(0x4885c9);               // test rcx, rcx
  w.ins(0x7412);                 // jz end
  w.ins(0x0fb606);               // movzx eax, byte [rsi]
  w.ins(0x488907);               // mov [rdi], rax
  w.ins(0x48ffc6);               // inc rsi
  w.ins(0x4883c708);             // add rdi, 8
  w.ins(0x48ffc9);               // dec rcx
  w.ins(0x75ee);                 // jnz the movzx
  w.ins(0x6a00);break;           // push 0
 case RtCopyC:{
  CopyC c=CopyC::of(val);int width=1<<c.log,rows=0;
  w.ins(0x5f5e);                          // pop rdi (C memory), pop rsi (record)
  w.ins(0x4881c7);w.word(c.at);           // add rdi, at
  if(c.rows){
   w.byte(0xba);w.word(c.rows);           // mov edx, rows
   w.ins(0x4989f0);rows=w.n;              // mov r8, rsi
   w.ins(0x498b7008);                     // mov rsi, [r8+8]
   w.ins(0x4989f9);}                      // mov r9, rdi
  w.ins(0x4881c6);w.word(8*(c.word+1));   // add rsi, the first word
  w.byte(0xb9);w.word(c.count);           // mov ecx, count
  int next=w.n;
  if(c.back){
   w.ins(c.sign?rt_sign[c.log]:rt_wide[c.log]); // load rax from [rdi]
   w.ins(0x488906);                       // mov [rsi], rax
  }else{
   w.ins(0x488b06);w.ins(rt_store[c.log]);}  // mov rax, [rsi], store it to [rdi]
  w.ins(0x4883c608);w.ins(0x4883c7);w.byte(width); // add rsi, 8; add rdi, width
  w.ins(0xffc9);w.byte(0x75);w.byte(next-w.n-1);   // dec ecx; jnz next
  if(c.rows){
   w.ins(0x498db9);w.word(c.stride);      // lea rdi, [r9+stride]
   w.ins(0x4983c008);                     // add r8, 8
   w.ins(0xffca);w.byte(0x75);w.byte(rows-w.n-1);} // dec edx; jnz rows
  w.ins(0x6a00);break;}                   // push 0
 case RtStrWords:
  w.ins(0x5e488b0e);             // pop rsi, mov rcx, [rsi] (length)
  w.ins(0x4c89fa);               // mov rdx, r15 (the header)
  w.ins(0x4d8d7ccf18);w.bump();  // lea r15, [r15+8*rcx+24]
  w.ins(0x488d7a18);             // lea rdi, [rdx+24] (the words)
  w.ins(0x48893a);w.ins(0x48894a08);w.ins(0x48894a10); // mov [rdx], rdi; [rdx+8] and [rdx+16], rcx
  w.byte(0x52);                  // push rdx
  w.ins(0x4883c608);             // add rsi, 8
  w.ins(0x4885c9);w.ins(0x7412); // test rcx, rcx; jz end
  w.ins(0x0fb606);               // movzx eax, byte [rsi]
  w.ins(0x488907);               // mov [rdi], rax
  w.ins(0x48ffc6);               // inc rsi
  w.ins(0x4883c708);             // add rdi, 8
  w.ins(0x48ffc9);               // dec rcx
  w.ins(0x75ee);break;           // jnz the movzx
 case RtPath:
  w.ins(0x488b3424);             // mov rsi, [rsp] (s)
  w.ins(0x488b0e);               // mov rcx, [rsi] (length)
  w.ins(0x488d7e08);             // lea rdi, [rsi+8]
  w.ins(0x31c0);                 // xor eax, eax
  w.ins(0x83c801);               // or eax, 1 (clears ZF for an empty text)
  w.ins(0xb000);                 // mov al, 0
  w.ins(0xf2ae);                 // repne scasb
  if(val){w.ins(0x0f95c0);w.ins(0x0fb6c0);w.ins(0x48890424);break;} // setne al; movzx eax, al; mov [rsp], rax
  w.require(0x75,BoundsTrap);    // jne ok
  rtStrToCstr(w);break;
 case RtClockMonoNs:
  w.ins(0x4883ec10);             // sub rsp, 16
  w.byte(0xbf);w.word(1);        // CLOCK_MONOTONIC
  w.ins(0x4889e6);               // mov rsi, rsp
  w.byte(0xb8);w.word(228);      // SYS_clock_gettime
  w.ins(0x0f05);                 // syscall
  w.ins(0x488b0424);             // mov rax, [rsp] (tv_sec)
  w.ins(0x4869c0);w.word(1000000000); // imul rax, rax, 1e9
  w.ins(0x4803442408);           // add rax, [rsp+8] (tv_nsec)
  w.ins(0x4883c410);             // add rsp, 16
  w.byte(0x50);break;            // push rax

 case RtEnvArg:{
  w.byte(0x59);                  // pop rcx (idx)
  w.ins(0x48ffc1);               // inc rcx (skip argv[0])
  w.byte(0x74);int wrapped=w.n;w.byte(0); // UINT64_MAX would alias argv[0]
  w.fixed(0x488b0425,Heap);// mov rax, [Heap] (kernel rsp)
  w.ins(0x483b08);               // cmp rcx, [rax] (argc)
  w.byte(0x73);int oob=w.n;w.byte(0);
  w.ins(0x488b44c808);           // mov rax, [rax + rcx*8 + 8]
  w.byte(0x50);                  // push rax
  rtStrFromCstr(w);
  w.byte(0xeb);int done=w.n;w.byte(0);
  w.put(wrapped,w.n-wrapped-1);w.put(oob,w.n-oob-1);
  w.ins(0x6a00);                 // push 0
  w.put(done,w.n-done-1);break;}

 case RtEnvVar:
  rtStrToCstr(w);                // [rsp] = cstr key
  emitLinux(w,LinuxGetenv,0);    // [rsp] = cstr val or 0
  rtStrFromCstr(w);break;        // [rsp] = Blood str or 0

 case RtStrCmp:{
  // (a: str, b: str) -> 0 (less), 1 (equal), 2 (greater); unsigned bytes, shorter first.
  w.ins(0x5f5e);                 // pop rdi (b), pop rsi (a)
  w.ins(0x4c8b06);               // mov r8, [rsi]  (a.len)
  w.ins(0x4c8b0f);               // mov r9, [rdi]  (b.len)
  w.ins(0x4c89c1);               // mov rcx, r8
  w.ins(0x4c39c9);               // cmp rcx, r9
  w.ins(0x490f47c9);             // cmova rcx, r9  (rcx = min(a.len, b.len))
  w.ins(0x4883c608);             // add rsi, 8
  w.ins(0x4883c708);             // add rdi, 8
  w.ins(0x4885c9);               // test rcx, rcx
  w.ins(0xf3a6);                 // repe cmpsb
  w.byte(0x74);int peq=w.n;w.byte(0); // je peq
  w.ins(0x0f93c0);               // setae al (1 if a[i]>b[i], 0 if a[i]<b[i])
  w.ins(0x0fb6c0);               // movzx eax, al
  w.ins(0x01c0);                 // add eax, eax (2 if greater, 0 if less)
  w.byte(0xeb);int done=w.n;w.byte(0); // jmp done
  w.put(peq,w.n-peq-1);
  w.ins(0x31c0);                 // xor eax, eax (0 if a.len < b.len)
  w.ins(0x4d39c8);               // cmp r8, r9
  w.byte(0x72);int done2=w.n;w.byte(0); // jb done
  w.ins(0x0f97c0);               // seta al (1 if a.len > b.len, 0 if equal)
  w.ins(0xffc0);                 // inc eax (2 if greater, 1 if equal)
  w.put(done,w.n-done-1);
  w.put(done2,w.n-done2-1);
  w.byte(0x50);break;}           // push rax

 case RtStrFromChar:{
  w.ins(0x5889c0);               // pop rax; mov eax, eax
  w.byte(0x3d);w.word(0x10ffff); // cmp eax, 0x10ffff
  w.byte(0x77);int rep=w.n;w.byte(0); // ja rep
  w.ins(0x89c281e2);w.word(0xfffff800u); // mov edx, eax; and edx, 0xfffff800
  w.ins(0x81fa);w.word(0xd800);  // cmp edx, 0xd800
  w.byte(0x75);int ok=w.n;w.byte(0); // jne ok
  w.put(rep,w.n-rep-1);
  w.byte(0xb8);w.word(0xfffd);   // mov eax, 0xfffd
  w.put(ok,w.n-ok-1);
  w.ins(0x4c89ff4157);           // mov rdi, r15; push r15
  w.ins(0x4983c710);w.bump();    // add r15, 16; bump()
  w.byte(0x3d);w.word(0x80);w.byte(0x73);int two=w.n;w.byte(0);
  w.ins(0x48c707);w.word(1);w.ins(0x884708); // len=1; [rdi+8]=al
  w.byte(0xe9);int d1=w.n;w.word(0);
  w.put(two,w.n-two-1);
  w.byte(0x3d);w.word(0x800);w.byte(0x73);int three=w.n;w.byte(0);
  w.ins(0x48c707);w.word(2);
  w.ins(0x89c2c1ea0680cac0ull);w.ins(0x885708);
  w.ins(0x243f0c80884709ull);
  w.byte(0xe9);int d2=w.n;w.word(0);
  w.put(three,w.n-three-1);
  w.byte(0x3d);w.word(0x10000);w.byte(0x73);int four=w.n;w.byte(0);
  w.ins(0x48c707);w.word(3);
  w.ins(0x89c2c1ea0c80cae0ull);w.ins(0x885708);
  w.ins(0x89c2c1ea0680e23full);w.ins(0x80ca80885709ull);
  w.ins(0x243f0c8088470aull);
  w.byte(0xe9);int d3=w.n;w.word(0);
  w.put(four,w.n-four-1);
  w.ins(0x48c707);w.word(4);
  w.ins(0x89c2c1ea1280caf0ull);w.ins(0x885708);
  w.ins(0x89c2c1ea0c80e23full);w.ins(0x80ca80885709ull);
  w.ins(0x89c2c1ea0680e23full);w.ins(0x80ca8088570aull);
  w.ins(0x243f0c8088470bull);
  w.patch(d1,w.n-d1-4);w.patch(d2,w.n-d2-4);w.patch(d3,w.n-d3-4);
  break;}

 default:
  w.ins(0x0f0b);break;
 }
 return w.n;
}
