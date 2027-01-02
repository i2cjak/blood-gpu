#pragma once
#include "literals.cuh"
#include <elf.h>
#include "abi.cuh"
#include <cub/block/block_scan.cuh>
// Fixed-size slots in the RX segment, shared by every function.
// Between the headers of the ELF and the traps: where a program that uses the state slots of std.rt starts.
constexpr int SlotSetup=232,SlotSetupBytes=23;
enum Trap {OverflowTrap=256, BoundsTrap=320, DivideTrap=384, HeapTrap=448, ShiftTrap=512, AssertTrap=592, RequiresTrap=672, EnsuresTrap=752};
static_assert(SlotSetup==sizeof(Elf64_Ehdr)+3*sizeof(Elf64_Phdr)&&SlotSetup+SlotSetupBytes<=OverflowTrap);
#include "x86_region.cuh"
#include "x86_linux.cuh"
#include "x86_rt.cuh"
#include "x86_float_fmt.cuh"
#include "x86_localtime.cuh"
#include "x86_buf.cuh"
#include "x86_bytes.cuh"
#include "x86_mem.cuh"
#include "x86_f16.cuh"
#include "x86_simd.cuh"
#include "x86_atomic.cuh"
// A null buffer only measures. Every operation has the same length in both modes.
// Plain: it writes, and the program starts no thread. Then buf is set and seg is 0, and no byte needs to ask for either.
template<bool Plain> struct WriterOf{
 unsigned char*buf;int n;
 int seg=0; // in a program that starts threads, the address of buf[0], see fixed()
 D bool threads()const{return !Plain&&seg;}
 D void put(int at,unsigned v){if(Plain||buf)buf[at]=v;}
 D void byte(unsigned v){put(n++,v);}
 D void word(unsigned v){for(int j=0;j<4;j++)byte(v>>(8*j));}
 D void quad(U v){word(v);word(v>>32);}
 D void patch(int at,int v){for(int j=0;j<4;j++)put(at+j,v>>(8*j));}
 // Instruction bytes in disassembly order. Use word/quad for little-endian immediates.
 D void ins(U v){int b=56;while(b&&!(v>>b))b-=8;for(;b>=0;b-=8)byte(v>>b);}
 // Instruction v with the operand [at], an address of the runtime page or the first heap words. v ends in its ModRM byte
 // for a SIB byte and that, 0x25. tail: the bytes of an immediate that follow. With threads it is fs:[rip+d] instead,
 // which is as long. The base of fs is 0 in the main thread, and in another how far its copy lies from `at`.
 D void fixed(U v,int at,int tail=0){
 if(threads()){byte(0x64);ins(v>>8|1);word(at-(seg+n+4+tail));}
 else{ins(v);word(at);}}
 // Fatal traps and normal process completion must terminate every thread.
 static constexpr int ExitGroup=231;
 D void stop(int code){byte(0xbf);word(code);byte(0xb8);word(ExitGroup);ins(0x0f05);}
 D void trapHandler(Trap slot,const char*msg){
 while(n<slot)byte(0);
 int len=0;while(msg[len])len++;
 byte(0xb8);word(1);byte(0xbf);word(2); // write(2, msg, len)
 byte(0xbe);word(Base+slot+34);byte(0xba);word(len);
 ins(0x0f05);stop(101);
 for(int j=0;j<len;j++)byte(msg[j]);}
 D void require(int cc,Trap trap=OverflowTrap){
 byte(cc);byte(7);byte(0xb8);word(Base+trap);ins(0xffe0);}
 D void bump(){fixed(0x4c3b3c25,Heap+8);require(0x76,HeapTrap);}
 D void local(Local l,int id,bool write){
 if(!l.reg){ins(write?0x488985:0x488b85);word(-40-8*id);}
 else{ins(l.reg<8?0x48:0x49);byte(write?0x89:0x8b);byte(0xc0+(l.reg&7));}}
 D void prologue(Function&h,int args){
 // allocate() uses rbx, r12, r13, r14 in that order.
 ins(0x554889e5);
 if(h.nl)byte(0x53);
 for(int j=1;j<4&&j<h.nl;j++)ins(0x4153+j);
 // Address-taken locals can spill even when four registers would suffice.
 bool spills=h.nl>4;
 for(int j=0;j<h.nl&&!spills;j++)spills=!h.locals[j].reg;
 if(spills){ins(0x4881ec);word(8*(h.nl+4-min(h.nl,4)));}
 // Spill addresses use original local IDs. Reserve space through the
 // highest spilled ID, independent of which four locals won registers.
 for(int j=0;j<args;j++){
 ins(0x488b85);word(16+8*(args-1-j));local(h.locals[j],j,true);}
 regionBegin(*this,h.mark);}
 D void pack(int a){
 ins(0x4c89f84981c7);word(8*(a+1));bump();
 ins(0x48c700);word(a);
 for(int j=a;j>0;j--){byte(0x59);
 ins(0x488988);word(8*j);}
 byte(0x50);}
 #include "x86_numeric.cuh"
 D void concat(){
 // [u64 length, bytes...] in a monotonic heap. Save both sources before bumping.
 ins(0x5a5e); // pop rdx, rsi; scratch rax
 ins(0x488b0e488b02);ins(0x4801c84c89ff);ins(0x41574d8d7c0708);bump();
 ins(0x48ab4883c608f3a4);ins(0x488b0a488d7208);ins(0xf3a4);}
 D void decimal(bool sign){
 byte(0x58);ins(0x4c89fe4983c720);bump();ins(0x4883c620); // rsi=end
 if(sign){ins(0x4989c04885c0);ins(0x790348f7d8);}
 ins(0x31c9bf);word(10);
 int again=n;
 ins(0x31d248f7f780c230);ins(0x48ffce881648ffc1);ins(0x4885c075);byte(again-n-1);
 if(sign){ins(0x4d85c07909);ins(0x48ffcec6062d);ins(0x48ffc1);}
 ins(0x4883ee0848890e56);}
 D void writeOut(){
 ins(0x5e488b164883c608); // string => rsi,rdx
 int loop=n;ins(0x4885d274);int done=n;byte(0);
 byte(0xb8);word(1);ins(0x89c70f054885c0);ins(0x7f05);ins(0x4889c2eb08); // rdx = -errno on failure, else 0
 ins(0x4801c64829c2eb);byte(loop-n-1);put(done,n-done-1);ins(0x6a00);}
 // On entry: rsp -> return address, record [2, code, parent rbp], last argument, ...
 D void enterClosure(Function&h,int save,U shape){
 int first=(unsigned)shape,count=shape>>32&0x7fffffff;
 if(shape>>63){ins(0x554889e14889e5);ins(0x4881ec);word(32+8*h.nl);}
 else{ins(0x488b442408);ins(0x554889e1488b6810);}
 ins(0x48898d);word(-40-8*save); // rcx=rsp to restore
 if(shape&PacketFrame){
 // Dispatch pushed one argument. Both locals are pinned. The packet
 // itself has code at +8, exactly where CallSlot reads it. The bare
 // entry uses its own frame and never reads a parent pointer at +16.
 ins(0x488b4110);local(h.locals[count&0x3fffffff],count&0x3fffffff,true);
 ins(0x488b00);local(h.locals[first],first,true);return;}
 for(int j=0;j<count;j++){
 ins(0x488b81);word(24+8*(count-1-j));local(h.locals[first+j],first+j,true);}}
 D void render(Job g,Function&h,Op u){
 int a=u.a;
 switch(u.op){
 case Push:
 if(u.val<=127){byte(0x6a);byte(u.val);}
 else if(u.val<=0x7fffffff){byte(0x68);word(u.val);}
 else{ins(0x48b8);quad(u.val);byte(0x50);}
 break;
 case Load:case Store:{
 // The operand stack is the interface between operations. Transfer one
 // word directly, using only rbp-relative spills or callee-saved registers.
 int reg=h.locals[a].reg;
 bool store=u.op==Store;
 if(reg){if(reg>=8)byte(0x41);byte((store?0x58:0x50)+(reg&7));}
 else{ins(store?0x8f85:0xffb5);word(-40-8*a);}
 break;}
 case Drop:byte(0x58);break;
 case PushError:byte(0x52);break;
 case Ret:case RetOk:case RetError:
 if(u.op==RetError)ins(0x5a31c0);
 else{byte(0x58);if(h.mark>0)n=regionEnd(*this,h.mark);if(u.op==RetOk)ins(0x31d2);}
 // Early returns may leave temporary values on the operand stack.
 if(h.nl){ins(0x488d65);byte(-8*min(h.nl,4));
 for(int j=3;j>0;j--)if(h.nl>j)ins(0x415b+j);
 byte(0x5b);}
 else ins(0x4889ec);
 ins(0x5dc3);break;
 case Uncaught:{
 // writev(2, [prefix, name bytes, newline], 3). Keep the two literals
 // adjacent after exit, so the handler needs just one RIP displacement.
 ins(0x58488d0d);int rel=n;word(0);
 ins(0x488d510f6a0152); // push newline length and address
 ins(0xff304883c00850); // name length and bytes
 ins(0x6a0f514889e6);   // prefix length and address, rsi = iov
 ins(0x6a035a6a025f);ins(0x6a14580f05);stop(1);
 patch(rel,n-rel-4);const char*msg="blood failure: \n";
 for(int j=0;j<16;j++)byte(msg[j]);break;}
 case RetLocal:byte(0xc3);break;
 case Forward: // rsp -> return address, provider, other arguments. The caller drops them all
 ins(0x488b442408);ins(0x488b80);word(8*(a+1));ins(0x488b80);word(8*(int(u.val>>32)+1));
 ins(0x4889442408);ins(0xffa0);word(8*(int(unsigned(u.val))+1));break;
 case CallLocal:case Jump:case Zero:
 if(u.op==Zero)ins(0x584885c00f84);else byte(u.op==CallLocal?0xe8:0xe9);
 // While measuring, forward targets and function starts are not available.
 word(buf ? h.pc[u.a]-n-4 : 0);break;
 case Address:case Invoke:case Dispatch:case CallSlot:{
 int args=u.op==Invoke?u.val:a;
 if(u.op==CallSlot){ins(0x488b0424ff90);word(8*(u.val+1));}
 else if(u.op==Dispatch)ins(0x58ffd0);
 else{if(u.op==Address)ins(0x488d05);else byte(0xe8);
 word(buf ? g.f[u.a].start-h.start-n-4 : 0);}
 if(u.op!=Address&&args){ins(0x4881c4);word(args*8);}
 byte(0x50);break;}
 case Neg:case '~':unary(u.op,a);break;
 case Not:ins(0x5883f00150);break;
 case Narrow:byte(0x58);extend(a?a:Byte);byte(0x50);break;
 case Convert:convert(a,u.val);break;
 case Bytes:{
 ins(0x488d050600000050);byte(0xe9);int j=n;word(0);
 // In the RX segment, CStr.Raw is [two fields, tag zero, pointer to bytes].
 // At publication n is relative to the final start of the function.
 if(u.val&CstrData){quad(2);quad(0);quad(buf?Base+h.start+n+8:0);}
 else quad(0);
 int end=a+(int)u.val;
 for(int z=a;z<end;z++){
 char c=g.s[z];
 if(z>0&&g.s[z-1]=='\n'){
 int skip=u.val>>40;while(skip--&&z<end&&(g.s[z]==' '||g.s[z]=='\t'))z++;
 if(z>=end)break;
 c=g.s[z];}
 if(u.val&RawBytes){byte(c);continue;}
 if(u.val&ByteData&&(c=='$'||(c=='\\'&&g.s[z+1]=='x'))){
 if(c!='$'){c=literal::hexDigit(g.s[z+2])*16+literal::hexDigit(g.s[z+3]);z+=3;}
 byte(c);continue;}
 if(c=='\\'){
 int v=0,next=literal::escape(g.s,z,end,v);if(next>0)z=next-1;
 if(v>=128){ // UTF-8
 int more=v<2048?1:v<65536?2:3;byte((more==1?192:more==2?224:240)|v>>6*more);
 while(more--)byte(128|(v>>6*more&63));
 continue;}
 c=v;}
 else if(c=='$'&&z+1<end&&g.s[z+1]=='$')z++;
 byte(c);}
 if(u.val&CstrData)byte(0);else patch(j+4,n-j-12);
 patch(j,n-j-4);break;}
 case Show:
 if(fp(a)){
   // Before layout, bytes bit 0 requests the shared formatter. A valid ELF
   // always exceeds Header, so this cannot alias a published length.
   if(!buf)atomicOr(&g.r->bytes,1);
   n=emitFloatShow(*this,a==Num::F32,buf?g.r->bytes-FloatFmtBytes-h.start:0);
 }else decimal(signedInt(a));
 break;
 case Cat:concat();break;
 case RtOp:
 if(a==RtLocaltime){
   if(!buf)atomicOr(&g.r->bytes,2);
   n=emitLocaltimeCall(*this,buf?g.r->ltStart-h.start:0);
 }else{
   if(!buf&&a==RtCBack)seg=g.r->features&StartsThreads; // only then its length depends on it
   n=emitRt(*this,a,u.val);}
 break;
 case LinuxOp:emitLinux(*this,a,u.val);break;
 case MemOp:
 if(!buf&&(a==MemStateGet||a==MemStateSet))atomicOr(&g.r->bytes,4); // see SlotSetup
 if(!buf&&a==MemTlsAddr)seg=g.r->features&StartsThreads;
 n=emitMem(*this,a,u.val);break;
 case AtomicOp:n=emitAtomic(*this,a,u.val);break;
 case SimdOp:n=emitSimd(*this,a,u.val);break;
 case BufOp:n=emitBuf(*this,a,u.val);break;
 case ByteOp:n=emitBytes(*this,a,int(u.val));break;
 case Write:writeOut();break;
 case Pack:pack(a);break;
 case Num::Intrinsic:intrinsic(a,u.val);break;
 case LocalAddr:ins(0x488d85);word(-40-8*a);byte(0x50);break;
 case FieldAddr:ins(0x48810424);word(8*(a+1));break;
 case IndexAddr:ins(0x5958483b08);require(0x72,BoundsTrap);ins(0x488d44c808);byte(0x50);break;
 case ImplTable:{
 // [count, code of each operation], in line. Addresses are absolute and known when published.
 int count=u.val;ins(0x488d050600000050);byte(0xe9);word(8*(count+1));quad(count);
 for(int s=0;s<count;s++){
 int op=a+1;while(buf&&g.d[op].slot!=s)op++;
 quad(buf?Base+g.f[op].start:0);}
 break;}
 case ViewArray:
 ins(0x58488b084c89fa);ins(0x4983c718);bump();
 ins(0x4883c008488902);ins(0x48894a0848894a10);byte(0x52);break;
 case ViewAddr:ins(0x595a483b4a08);require(0x72,BoundsTrap);ins(0x488b12488d04ca50);break;
 case LoadInd:ins(0x58ff30);break;
 case HeapMark:ins(0x4c89bd);word(-40-8*a);break;
 case HeapReset:regionLoad(*this,a);poisonOpen(*this);ins(0x4989cf);poisonClose(*this);break;
 case HeapNop:break;
 case StoreInd:ins(0x5958488908);if(h.mark==RegionConst)regionPin(*this);break;
 case Fill:
 ins(0x584c89ff57b9);word(a); // rax=value, rdi=record, rcx=length
 ins(0x4981c7);word(8*(a+1));bump();
 ins(0x48890f4883c708);ins(0xf348ab);break;
 case Check:ins(0x5885c0);require(0x75,a==1?RequiresTrap:a==2?EnsuresTrap:AssertTrap);break;
 case Dup:ins(0xff3424);break;
 case CodeAddr:ins(0x488d05);word(buf?h.pc[a]-n-4:0);byte(0x50);break;
 case Slot:byte(0xb8);word(Heap+HeapBytes+8*a);byte(0x50);break;
 case FramePtr:byte(0x55);break;
 case EnterClosure:enterClosure(h,a,u.val);break;
 case LeaveClosure:
 if(u.val==1)ins(0x5a31c0);else{byte(0x58);if(u.val)ins(0x31d2);}
 ins(0x488ba5);word(-40-8*a);ins(0x5dc3);break;
 case Constant:{
 // A static string of a characters.
 ins(0x488d050300000050);ins(0xeb);byte(8+a);quad(a);
 for(int j=0;j<a;j++)byte(u.val>>8*j);break;}
 case SetField:ins(0x5958488988);word(8*(a+1));break;
 case SetIndex:
 ins(0x5a5958483b08);require(0x72,BoundsTrap);ins(0x488954c808);break;
 case Copy:
 ins(0x5e488b0e48ffc1); // rsi=source, rcx=len+1
 ins(0x4c89ff4157);ins(0x4d8d3ccf);bump();ins(0xf348a5);break;
 case Field:ins(0x58488b80);word(8*(a+1));byte(0x50);break;
 case Length:ins(0x58ff30);break;
 case Index:ins(0x5958483b08);require(0x72,BoundsTrap);ins(0xff74c808);break;
 default:binary(u.op,a);break;}}
};
using Writer=WriterOf<false>;
// Keep the variable-length encoder separate from the block scan. With the two
// inlined together on sm_120, divergent opcodes in Vec.retain produced wrong
// offsets even for a fixed-size comparison. The return value is just a length.
// Of the Job it needs only the text and the report. A whole one would be copied for every call.
D __noinline__ int operationBytes(char*s,Report*r,Function&h,Op u){
 Job g;g.s=s;g.r=r;Writer w{nullptr,0};w.render(g,h,u);return w.n;}
// One block scans each function's operations. Stage lengths densely in
// the idle ELF buffer, even when the declaration ids are sparse.
// image: the function is part of a program, maybe without main reaching it. Notes a quote that only a deriver can evaluate.
template<int Lanes,bool image=false> D __forceinline__ void measureFunction(Job g,int i,int slot){
 int*lengths=reinterpret_cast<int*>(g.out);
 Decl&d=g.d[i];if(!d.hasBody()){
 if(!threadIdx.x)lengths[slot]=0;return;}
 using Scan=cub::BlockScan<int,Lanes>;
 __shared__ typename Scan::TempStorage scratch;
 Function&h=g.f[i];
 Writer w{nullptr,0};w.prologue(h,d.flags&HasCloneFn?1:d.inputs());
 int total=w.n;
 for(int first=0;first<h.no;first+=Lanes){
 int j=first+threadIdx.x,offset,sum;
 int len=j<h.no?operationBytes(g.s,g.r,h,h.ir[j]):0;
 if(image&&j<h.no&&h.ir[j].op==Check&&h.ir[j].a==QuoteCheck)atomicOr(&g.r->features,HoldsQuote);
 Scan(scratch).ExclusiveSum(len,offset,sum);
 if(j<h.no)h.pc[j]=total+offset;
 total+=sum;
 __syncthreads();}
 if(!threadIdx.x)lengths[slot]=h.pc[h.no]=h.len=total;}
template<int Lanes> D __forceinline__ void measureCode(Job&g,int part){
 int i=g.base+blockIdx.x;
 if(g.r->idle()||!g.mine(i,part))return;
 if(g.r->nf-g.base>g.room/4){if(!blockIdx.x&&!threadIdx.x)g.error(8,g.n);return;}
 measureFunction<Lanes>(g,i,i-g.base); // main has block 0, but its length its own place
}
KERNEL void generate(Job g){measureCode<64>(g,Everyone);}
// Large programs have mostly short functions, where a second warp would find nothing to do.
KERNEL void generateWarp(Job g,int part){measureCode<32>(g,part);}
template<bool sparse>
D __forceinline__ void layoutFunctions(Job g,const int*ids,int count){
 if(g.r->error)return;
 // One CTA scans successive tiles in declaration order. All lanes see
 // the same block aggregate, including in the final zero-padded tile.
 using Scan=cub::BlockScan<int,256>;
 __shared__ Scan::TempStorage scratch;
 int total=Header;
 const int*lengths=reinterpret_cast<const int*>(g.out);
 constexpr int Items=4;
 for(int first=0;first<count;first+=256*Items){
   int j=first+Items*threadIdx.x,words[Items],offset[Items],sum;
   #pragma unroll
   for(int k=0;k<Items;k++)words[k]=j+k<count?lengths[j+k]:0;
   Scan(scratch).ExclusiveSum(words,offset,sum);
   #pragma unroll
   for(int k=0;k<Items;k++)if(words[k])g.f[sparse?ids[j+k]:g.base+j+k].start=total+offset[k];
   total+=sum;
   __syncthreads();
 }
 // All lanes agree before lane zero replaces the request with ELF size.
 bool fmt=__syncthreads_or(threadIdx.x==0&&(g.r->bytes&1));
 bool lt=__syncthreads_or(threadIdx.x==0&&(g.r->bytes&2));
 int end=total;
 if(lt)end=((end+7)&~7)+LocaltimeBytes;
 if(fmt)end=((end+7)&~7)+FloatFmtBytes;
 if(end>g.room){if(!threadIdx.x)g.error(8,g.n);return;}
 if(lt){
   int start=(total+7)&~7;
   if(threadIdx.x<start-total)g.out[total+threadIdx.x]=0;
   copyLocaltime(g.out+start);
   if(!threadIdx.x)g.r->ltStart=start;
 }
 if(fmt){
   int prev=lt?((total+7)&~7)+LocaltimeBytes:total;
   int start=end-FloatFmtBytes;
   if(threadIdx.x<start-prev)g.out[prev+threadIdx.x]=0;
   copyFloatFmt(g.out+start);
 }
 // Lane one writes the disjoint startup area. Keep its immediate values
 // out of the ELF and trap writer's live register set.
 if(threadIdx.x==1){
 Writer w{g.out,InitStub};
 // Save kernel rsp at [Heap] and mmap up to 16 GiB NORESERVE (halving down to 64 MiB),
 // falling back to the static 64 MiB PT_LOAD heap at Heap+24 if all mmap attempts fail.
 w.ins(0x48892425);w.word(Heap);           // mov [Heap], rsp
 // What std.rt expects in its state slots: STATE_ARGC, STATE_ARGV and STATE_ENVIRON.
 w.ins(0x488b0424);                        // mov rax, [rsp]
 w.ins(0x48890425);w.word(RtBss+8*9);
 w.ins(0x488d4c2408);                      // lea rcx, [rsp+8]
 w.ins(0x48890c25);w.word(RtBss+8*10);
 w.ins(0x488d44c108);                      // lea rax, [rcx+8*rax+8]
 w.ins(0x48890425);w.word(RtBss+8*16);
 // A standard stream that the caller closed becomes /dev/null, so that no file takes its number.
 w.ins(0x31ff);                            // xor edi, edi
 int stream=w.n;
 w.ins(0x6a015e6a4858);w.ins(0x0f05);      // rsi = F_GETFD, eax = SYS_fcntl; syscall
 w.ins(0x85c0);w.byte(0x79);int opened=w.n;w.byte(0); // test eax, eax; jns opened
 w.ins(0x578d7701d1ee);                    // push rdi; esi = (rdi+1)/2: O_RDONLY for 0, else O_WRONLY
 w.byte(0xe8);w.word(10);                  // call over the path
 w.quad(0x6c756e2f7665642full);w.byte('l');w.byte(0); // "/dev/null"
 w.ins(0x5f6a0258);w.ins(0x0f05);w.byte(0x5f); // pop rdi; eax = SYS_open; syscall; pop rdi
 w.put(opened,w.n-opened-1);
 w.ins(0xffc783ff03);w.byte(0x72);w.byte(stream-w.n-1); // inc edi; cmp edi, 3; jb stream
 w.ins(0x48be);w.quad(16ull<<30);          // mov rsi, 16 GiB
 int tryMmap=w.n;
 w.ins(0x31ff);                            // xor edi, edi (addr=NULL)
 w.ins(0x6a035a);                          // edx = PROT_READ|PROT_WRITE
 w.ins(0x41ba);w.word(0x4022);             // mov r10d, MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE
 w.ins(0x4983c8ff);                        // or r8, -1 (fd)
 w.ins(0x4531c9);                          // xor r9d, r9d (offset=0)
 w.ins(0x6a0958);                          // eax = SYS_mmap
 w.ins(0x0f05);                            // syscall
 w.ins(0x483d);w.word(0xfffff001u);        // cmp rax, -4095
 w.byte(0x72);int mmapOk=w.n;w.byte(0);    // jb mmapOk
 w.ins(0x48d1ee);                          // shr rsi, 1
 w.ins(0x4881fe);w.word(HeapBytes);        // cmp rsi, 64 MiB
 w.byte(0x73);w.byte(tryMmap-w.n-1);       // jae tryMmap
 w.ins(0x41bf);w.word(Heap+24);            // mov r15d, Heap+24 (fallback start)
 w.byte(0xb8);w.word(Heap+HeapBytes);      // mov eax, Heap+HeapBytes (fallback limit)
 w.byte(0xeb);int storeLim=w.n;w.byte(0);  // jmp storeLim
 w.put(mmapOk,w.n-mmapOk-1);
 w.ins(0x4989c7);                          // mov r15, rax
 w.ins(0x4801f0);                          // add rax, rsi (limit = base + size)
 w.put(storeLim,w.n-storeLim-1);
 w.ins(0x48890425);w.word(Heap+8);         // mov [Heap+8], rax
 w.byte(0xe8);w.word(g.f[g.r->entry].start-w.n-4);
 w.ins(0x89c7b8);w.word(Writer::ExitGroup);w.ins(0x0f05);
 while(w.n<Header)w.byte(0);}
 if(threadIdx.x)return;
 bool slots=g.r->bytes&4;
 total=end;
 g.r->bytes=total;
 auto e=(Elf64_Ehdr*)g.out;*e={};
 e->e_ident[0]=127;e->e_ident[1]='E';e->e_ident[2]='L';e->e_ident[3]='F';
 e->e_ident[4]=2;e->e_ident[5]=1;e->e_ident[6]=1;
 e->e_type=ET_EXEC;e->e_machine=EM_X86_64;e->e_version=1;
 e->e_ehsize=sizeof(*e);e->e_phoff=sizeof(*e);e->e_phentsize=sizeof(Elf64_Phdr);e->e_phnum=3;
 auto p=(Elf64_Phdr*)(e+1);
 p[0]={PT_LOAD,PF_R|PF_X,0,Base,Base,(U)total,(U)total,4096};
 p[1]={PT_LOAD,PF_R|PF_W,0,RtBss,RtBss,0,Heap-RtBss+HeapBytes+8*(U)g.r->nf,4096};
 p[2]={PT_GNU_STACK,PF_R|PF_W,0,0,0,0,0,16};
 Writer w{g.out,SlotSetup};
 if(slots){ // no limit in STATE_HEAP_DEADLINE and STATE_COPY_DEADLINE: or qword [slot], -1
 w.ins(0x48830c25);w.word(RtBss+8*5);w.byte(255);
 w.ins(0x48830c25);w.word(RtBss+8*15);w.byte(255);
 w.byte(0xe9);w.word(InitStub-w.n-4);}
 w.trapHandler(OverflowTrap,"blood trap: integer_overflow\n");
 w.trapHandler(BoundsTrap,"blood trap: bounds_check\n");
 w.trapHandler(DivideTrap,"blood trap: division_by_zero\n");
 w.trapHandler(HeapTrap,"blood trap: heap_exhaustion\n");
 w.trapHandler(ShiftTrap,"blood trap: shift_out_of_bounds\n");
 w.trapHandler(AssertTrap,"blood trap: assertion_failed\n");
 w.trapHandler(RequiresTrap,"blood trap: requires_violation\n");
 w.trapHandler(EnsuresTrap,"blood trap: ensures_violation\n");
 while(w.n<InitStub)w.byte(0);
 e->e_entry=Base+(slots?SlotSetup:InitStub);}
// A failed publication is reported before the host downloads or executes an ELF.
constexpr int InvalidCodeOffset=18;
// Offsets are final, so each operation is written in place with its displacement resolved.
template<bool Plain> D __forceinline__ void publishFunction(Job g,int i){
 Decl&d=g.d[i];if(!d.hasBody())return;
 Function&h=g.f[i];WriterOf<Plain> w{g.out+h.start,0,!Plain&&g.r->features&StartsThreads?Base+h.start:0};
 if(!threadIdx.x){
 w.prologue(h,d.flags&HasCloneFn?1:d.inputs());
 if(w.n!=h.pc[0])g.error(InvalidCodeOffset,g.n);}
 // Read once: after a write to the output the compiler would load them again. pc[no] is len.
 const Op*ir=h.ir;const int*pc=h.pc;int no=h.no,len=h.len;
 for(int j=threadIdx.x;j<no;j+=blockDim.x){
 int start=pc[j],end=pc[j+1];
 if(unsigned(start)>unsigned(end)||unsigned(end)>unsigned(len)){
 g.error(InvalidCodeOffset,g.n);return;}
 w.n=start;w.render(g,h,ir[j]);
 if(w.n!=end){g.error(InvalidCodeOffset,g.n);return;}}}

KERNEL void layout(Job g){if(!g.r->idle())layoutFunctions<false>(g,nullptr,g.r->nf-g.base);}
// The host does not know yet whether resolve found a program that starts threads. This one leaves such a
// program alone, and the host launches publishThreads once it has the report.
KERNEL void publish(Job g){
 int i=g.base+blockIdx.x;
 if(!g.r->idle()&&!(g.r->features&StartsThreads)&&i<g.r->nf)publishFunction<true>(g,i);
}
KERNEL void publishThreads(Job g){
 int i=g.base+blockIdx.x;
 if(!g.r->idle()&&i<g.r->nf)publishFunction<false>(g,i);
}

// Resident std path. Marking supplies the sorted, closed set of code ids
// including entry. Keep nf and call targets in the original id space.
// Any positive grid size works. Instantiate only for resident builds.
template<class=void>
KERNEL void generateReached(Job g,const int*ids,const int*count){
 int n=*count;
 if(blockIdx.x>=n&&n>0)return;
 if(__syncthreads_or(g.r->error!=0))return;
 if(n<=0||n>g.r->nf||n>g.room/4){
   if(!blockIdx.x&&!threadIdx.x)g.error(8,g.n);
   return;
 }
 for(int j=blockIdx.x;j<n;j+=gridDim.x){
   int i=ids[j];
   if(unsigned(i)>=unsigned(g.r->nf)||(j&&ids[j-1]>=i)){
     if(!threadIdx.x)g.error(8,g.n);
     return;
   }
   measureFunction<64,true>(g,i,j);
 }
}
template<class=void>
KERNEL void layoutReached(Job g,const int*ids,const int*count){
 layoutFunctions<true>(g,ids,*count);
}
template<class=void>
KERNEL void publishReached(Job g,const int*ids,const int*count){
 if(g.r->error||g.r->features&StartsThreads)return; // see publish
 int n=*count;
 for(int j=blockIdx.x;j<n;j+=gridDim.x)publishFunction<true>(g,ids[j]);
}
template<class=void>
KERNEL void publishReachedThreads(Job g,const int*ids,const int*count){
 if(g.r->error)return;
 int n=*count;
 for(int j=blockIdx.x;j<n;j+=gridDim.x)publishFunction<false>(g,ids[j]);
}
