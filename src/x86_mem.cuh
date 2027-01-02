#pragma once
#include "mem_ops.cuh"
#include "x86_sha256.cuh"
#include "x86_region.cuh"

D const char*trapMessage(int id){
 switch(id){
 case 1:return "blood trap: integer_overflow\n";
 case 2:return "blood trap: division_by_zero\n";
 case 3:return "blood trap: shift_out_of_bounds\n";
 case 4:return "blood trap: bounds_check\n";
 case 5:return "blood trap: requires_violation\n";
 case 6:return "blood trap: ensures_violation\n";
 case 7:return "blood trap: arena_out_of_memory\n";
 case 8:return "blood trap: step_budget_exceeded\n";
 case 9:return "blood trap: assertion_failed\n";
 case 10:return "blood trap: utf8_boundary\n";
 case 11:return "blood trap: heap_budget_exceeded\n";
 case 12:return "blood trap: callback_off_thread\n";
 case 13:return "blood trap: host_memory_limit\n";
 case 14:return "blood trap: host_depth_limit\n";
 case 15:return "blood trap: buffer_copy_budget_exceeded\n";
 case 16:return "blood trap: host_step_limit\n";
 case 17:return "blood trap: empty_read\n";
 case 18:return "blood trap: use_after_free\n";
 case 19:return "blood trap: double_free\n";
 case 20:return "blood trap: change_under_view\n";
 case 21:return "blood trap: deadlock\n";
 default:return "blood trap: unknown\n";
 }}

// [rsp] = b, [rsp+8] = a -> the low 64 bits of their carry-less product. Like Blood's --dev build, it asks the CPU
// once whether it has pclmulqdq and works bit by bit where it does not. Clobbers rcx, rdx, rsi, rdi, xmm0 and xmm1.
template<class W> D void carrylessProduct(W&w){
 w.ins(0x5e5f);                                    // pop rsi; pop rdi
 int again=w.n;
 w.ins(0x8b0425);w.word(ClmulState);               // mov eax, [state]
 w.ins(0x83f801);                                  // cmp eax, 1
 w.byte(0x77);int has=w.n;w.byte(0);               // ja has
 w.byte(0x74);int slow=w.n;w.byte(0);              // je slow
 w.ins(0x53b8);w.word(1);w.ins(0x0fa25b);          // push rbx; mov eax, 1; cpuid; pop rbx
 w.ins(0xd1e983e101ffc1);                          // ecx = (ecx >> 1 & 1) + 1
 w.ins(0x890c25);w.word(ClmulState);               // mov [state], ecx
 w.byte(0xeb);w.byte(again-w.n-1);                 // jmp again
 w.put(has,w.n-has-1);
 w.ins(0x66480f6ec7);w.ins(0x66480f6ece);          // movq xmm0, rdi; movq xmm1, rsi
 w.ins(0x660f3a44c1);w.byte(0);                    // pclmulqdq xmm0, xmm1, 0
 w.ins(0x66480f7ec0);                              // movq rax, xmm0
 w.byte(0xeb);int end=w.n;w.byte(0);               // jmp end
 w.put(slow,w.n-slow-1);
 w.ins(0x31c0);                                    // xor eax, eax
 int bit=w.n;
 w.ins(0x48d1ef);w.ins(0x7303);w.ins(0x4831f0);    // shr rdi, 1; jnc +3; xor rax, rsi
 w.ins(0x4801f6);w.ins(0x4885ff);                  // add rsi, rsi; test rdi, rdi
 w.byte(0x75);w.byte(bit-w.n-1);                   // jnz bit
 w.put(end,w.n-end-1);
 w.byte(0x50);}                                    // push rax
template<class W> D int emitMem(W w,int sub,U val){
 switch(sub){
 case MemAlloc:
  // String payloads may leave r15 unaligned. Bound the request before
  // rounding, so neither the size nor the end pointer can wrap.
  w.ins(0x584885c0);w.require(0x79,HeapTrap); // size < 2^63, bump checks available bytes
  w.ins(0x4983c7074983e7f8);
  w.ins(0x4883c0074883e0f8);
  w.ins(0x4c89fa4901c7);w.bump();w.byte(0x52); // mov rdx,r15; add r15,rax; bump; push rdx
  if(!val)regionPin(w); // the address is a plain u64, so no release may reach it. val: nothing uses it after the call it is for
  break;
 case MemFree:
  w.ins(0x586a00);break;
 case MemLoadU8:
  w.ins(0x59580fb6040850);break;           // pop rcx; pop rax; movzx eax,[rax+rcx]; push rax
 case MemLoadU64:
 case MemAtomicLoadU64:
  w.ins(0x5958ff3408);break;               // pop rcx; pop rax; push [rax+rcx]
 case MemStoreU8:
  w.ins(0x5a59588814086a00);break;         // pop rdx,rcx,rax; mov [rax+rcx],dl; push 0
 case MemStoreU64:
  w.ins(0x5a595848891408);w.ins(0x6a00);break;
 case MemAtomicStoreU64:
  w.ins(0x5a595848871408);w.ins(0x6a00);break; // xchg [rax+rcx], rdx
 case MemAtomicAddI64:
  w.ins(0x5a5958);w.ins(0xf0480fc1140852);break; // lock xadd [rax+rcx], rdx; push rdx
 case MemCopy:
  w.ins(0x59585e4801c6);                   // pop rcx(n),rax(soff),rsi(src); add rsi,rax
  w.ins(0x585f4801c7);                     // pop rax(doff),rdi(dst); add rdi,rax
  w.ins(0xf3a46a00);break;                 // rep movsb; push 0
 case MemMove:{
  w.ins(0x59585e4801c6);
  w.ins(0x585f4801c7);
  w.ins(0x4885c9);w.byte(0x74);int done1=w.n;w.byte(0);
  w.ins(0x4839f7);w.byte(0x76);int fwd=w.n;w.byte(0);
  w.ins(0x4801ce48ffce);                   // add rsi,rcx; dec rsi
  w.ins(0x4801cf48ffcf);                   // add rdi,rcx; dec rdi
  w.ins(0xfdf3a4fc);                       // std; rep movsb; cld
  w.byte(0xeb);int done2=w.n;w.byte(0);
  w.put(fwd,w.n-fwd-1);
  w.ins(0xf3a4);                           // rep movsb
  w.put(done1,w.n-done1-1);w.put(done2,w.n-done2-1);
  w.ins(0x6a00);break;}
 case MemCmp:{
  w.ins(0x595f5e);                         // pop rcx(n), rdi(rhs), rsi(lhs)
  w.ins(0x31c04885c9);w.byte(0x74);int done1=w.n;w.byte(0);
  w.ins(0xf3a6);w.byte(0x74);int done2=w.n;w.byte(0);
  w.ins(0x0fb646ff);                       // movzx eax, byte [rsi-1]
  w.ins(0x0fb657ff);                       // movzx edx, byte [rdi-1]
  w.ins(0x4829d0);                         // sub rax, rdx
  w.put(done1,w.n-done1-1);w.put(done2,w.n-done2-1);
  w.byte(0x50);break;}
 case MemSlicePtr:
  w.ins(0x584883c00850);break;             // pop rax; add rax,8; push rax
 case MemStrParts:
  regionPin(w); // hands out the address of the text as a plain u64, like MemAlloc
  w.ins(0x5e4c89f84983c720);w.bump();      // pop rsi; mov rax,r15; add r15,32; bump
  w.ins(0x48c70003000000);                 // mov qword [rax], 3
  w.ins(0x488d560848895008);               // lea rdx,[rsi+8]; mov [rax+8],rdx
  w.ins(0x488b1648895010);                 // mov rdx,[rsi]; mov [rax+16],rdx
  w.ins(0x4889501850);break;               // mov [rax+24],rdx; push rax
 case MemStrFromParts:{
  w.ins(0x58595e);                         // pop rax(cap), rcx(len), rsi(data)
  w.ins(0x4c89ff4157);                     // mov rdi,r15; push r15
  // std/rt/str.blood: str_small_words packs the length into byte 23.
  // Tags outside 0x80..0x9f (including borrowed 0xb0) use pointer/length.
  w.ins(0x4889c248c1ea38);                // mov rdx,rax; shr rdx,56
  w.ins(0x80ea8080fa20);                  // sub dl,128; cmp dl,32
  w.byte(0x73);int raw=w.n;w.byte(0);
  w.ins(0x80fa17);w.require(0x76,BoundsTrap); // inline length <= 23
  w.ins(0x4983c720);w.bump();              // header plus three payload words
  w.ins(0x48891748897708);                // [rdi]=rdx; [rdi+8]=rsi
  w.ins(0x48894f1048894718);              // [rdi+16]=rcx; [rdi+24]=rax
  w.byte(0xeb);int done=w.n;w.byte(0);
  w.put(raw,w.n-raw-1);
  w.ins(0x4885c9);w.require(0x79,HeapTrap); // len < 2^63 before adding header and padding
  w.ins(0x488d410f4883e0f8);               // lea rax,[rcx+15]; and rax,-8
  w.ins(0x4901c7);w.bump();
  w.ins(0x4889c848abf3a4);                // mov rax,rcx; stosq; rep movsb
  w.put(done,w.n-done-1);break;}
 case MemLoadU32Le:
 case MemLoadU64Le:{
  int width=sub==MemLoadU32Le?4:8;
  w.ins(0x5958);                           // pop rcx(at), rax(slice)
  w.ins(0x488d51);w.byte(width);           // lea rdx, [rcx+width]
  w.ins(0x4839ca);w.require(0x73,BoundsTrap); // cmp rdx, rcx; jae ok
  w.ins(0x483b10);w.require(0x76,BoundsTrap); // cmp rdx, [rax]; jbe ok
  if(width==4)w.ins(0x8b44080850);         // mov eax,[rax+rcx+8]; push rax
  else w.ins(0xff740808);                  // push qword [rax+rcx+8]
  break;}
 case MemStoreU16Le:
 case MemStoreU32Le:
 case MemStoreU64Le:{
  int width=sub==MemStoreU16Le?2:sub==MemStoreU32Le?4:8;
  w.ins(0x5a5958);                         // pop rdx(val), rcx(at), rax(slice)
  w.ins(0x4c8d41);w.byte(width);           // lea r8, [rcx+width]
  w.ins(0x4939c8);w.require(0x73,BoundsTrap);
  w.ins(0x4c3b00);w.require(0x76,BoundsTrap);
  if(width==2)w.ins(0x6689540808);
  else if(width==4)w.ins(0x89540808);
  else w.ins(0x4889540808);
  w.ins(0x6a00);break;}
 case MemFloatRound:{
  bool isF64=(val&4)!=0;
  int mode=(int)(val&3);
  unsigned imm=mode==0?0x09u:mode==1?0x0au:0x0bu;
  w.byte(0x58);                            // pop rax
  w.ins(isF64?0x66480f6ec0:0x660f6ec0);    // movq/movd xmm0, rax
  w.ins(0x660f3a);w.byte(isF64?0x0b:0x0a);w.byte(0xc0);w.byte(imm); // roundsd/ss
  w.ins(isF64?0x66480f7ec0:0x660f7ec0);    // movq/movd rax, xmm0
  w.byte(0x50);break;}
 case MemTrap:{
  w.ins(0x5958); // discard site, pop trap kind
  if(val){w.byte(0xb8);w.word(Base+val);w.ins(0xffe0);break;}
  // std.rt.TRAP_* IDs 1..21 with bit 7 denoting fatal traps. Resolve
  // a dynamic kind against length-prefixed messages relative to RIP.
  w.ins(0x83e07f83f815);w.require(0x76,BoundsTrap);
  w.ins(0x486bc030); // imul rax,rax,48
  w.ins(0x488d35);int disp=w.n;w.word(0);
  w.ins(0x4801c60fb616);w.ins(0x48ffc66a025f); // rsi=message, edx=len
  w.ins(0x6a01580f05);w.stop(101);
  w.patch(disp,w.n-disp-4);
  for(int i=0;i<22;i++){
   const char*msg=trapMessage(i);
   int len=0;while(msg[len])len++;
   w.byte(len);for(int j=0;j<47;j++)w.byte(j<len?msg[j]:0);
  }
  break;}
 case MemBufDataPtr:
  w.ins(0x58ff30);break;                   // pop rax; push qword [rax] (data ptr of {data,len,cap})
 case MemFence:
  w.ins(0x580faef06a00);break;             // pop rax; mfence; push 0
 case MemGetTid:
  w.byte(0xb8);w.word(186);w.ins(0x0f0550);break; // mov eax, 186 (SYS_gettid); syscall; push rax
 case MemStateGet:
  // Dedicated 4 KiB Runtime BSS page at RtBss = Heap - 4096 (p[1] starts at RtBss).
  // The slot is a u8, so with threads a shorter copy of it leaves room for the prefix fs.
  w.ins(w.threads()?0x5889c064ff34c5:0x580fb6c0ff34c5);w.word(RtBss);break;
 case MemStateSet:
  w.ins(w.threads()?0x5a5889c064:0x5a580fb6c0);w.ins(0x488914c5);w.word(RtBss);w.ins(0x6a00);break;
 case MemTlsAddr:
  // val: how many words before it
  if(w.threads()){w.fixed(0xff3425,ThreadDelta);w.ins(0x48810424);w.word(RtBss+2048-8*int(val));break;} // push [delta]; add qword [rsp], address
  w.byte(0xb8);w.word(RtBss+2048-8*int(val));w.byte(0x50);break;
 case MemRootAddr:
  w.byte(0xb8);w.word(RtBss+3072);w.byte(0x50);break;
 case MemClmul:carrylessProduct(w);break;
 case MemHeapCount:
  w.ins(0x488b0425);w.word(HeapCounts+8*val);        // mov rax, [counter]
  if(val==2)w.ins(0x4c01f8);                         // add rax, r15
  w.byte(0x50);break;
 case MemFutexWait:{
  // (addr, expected) -> futex(rdi=addr, esi=128 FUTEX_WAIT_PRIVATE, edx=expected, r10=0, r8=0, r9=0)
  // While C can call nothing of ours (BackHeap is 0) there is no signal handler and no second thread, so
  // nobody can change the word: if it still has the expected value, say so and stop instead of waiting forever.
  const char*msg=trapMessage(21);int len=0;while(msg[len])len++;
  w.ins(0x5a5f);                           // pop rdx(expected), pop rdi(addr)
  w.fixed(0x48833c25,BackHeap,1);w.byte(0); // cmp qword [BackHeap], 0
  w.byte(w.threads()?0xeb:0x75);w.byte(36+len);  // jne futex, or with threads jmp
  w.ins(0x3917);w.byte(0x75);w.byte(53+len); // cmp [rdi], edx; jne done
  w.ins(0x488d35);w.word(25);w.byte(0xba);w.word(len); // lea rsi, [message]; mov edx, len
  w.ins(0x6a025f);w.ins(0x6a0158);w.ins(0x0f05);w.stop(101); // write(2, rsi, rdx); exit_group(101)
  for(int j=0;j<len;j++)w.byte(msg[j]);
  w.byte(0xbe);w.word(128);                // futex: mov esi, FUTEX_WAIT_PRIVATE
  w.ins(0x4531d24531c0);w.ins(0x4531c9);   // xor r10d,r10d; xor r8d,r8d; xor r9d,r9d
  w.byte(0xb8);w.word(202);w.ins(0x0f05);  // mov eax, 202; syscall
  w.ins(0x6a00);break;}                    // done: push 0
 case MemFutexWake:
  // (addr) -> futex(rdi=addr, esi=129 FUTEX_WAKE_PRIVATE, edx=val, r10=0, r8=0, r9=0)
  w.byte(0x5f);                            // pop rdi(addr)
  w.byte(0xbe);w.word(129);                // mov esi, FUTEX_WAKE_PRIVATE
  w.byte(0xba);w.word((unsigned)val);      // mov edx, count
  w.ins(0x4531d24531c0);w.ins(0x4531c9);
  w.byte(0xb8);w.word(202);w.ins(0x0f056a00);break;
 case MemRecordAddr:
  // Raw u64 address of a heap record's payload (ptr + 8); pin region floor so no release frees it.
  regionPin(w);
  w.ins(0x584883c00850);break;             // pop rax; add rax, 8; push rax
 case MemKeep:
  // The heap has at most 16 GiB and ends at the limit in its second word. A number that looks
  // like an address there only keeps memory for longer.
  w.ins(0x584c39f87319);                   // pop rax; cmp rax, r15; jae done
  w.fixed(0x488b0c25,Floor-8);       // mov rcx, [limit]
  w.ins(0x4829c1);w.ins(0x48c1e922);       // rcx = (limit - rax) >> 34
  w.ins(0x7508);regionPin(w);              // jne done
  w.ins(0x6a00);break;                     // done: push 0
 case MemSettle:
  w.ins(0x584883c018);w.ins(0x4c39f87408); // pop rax; add rax, 24; cmp rax, r15; je past the pin
  regionPin(w);w.ins(0x6a00);break;        // push 0
 case MemCrc32Ieee:{
  w.ins(0x5e58);                           // pop rsi (slice), pop rax (crc)
  w.ins(0xf7d0);                           // not eax
  w.ins(0x488b4e08);                       // mov rcx, [rsi+8] (len)
  w.ins(0x488b36);                         // mov rsi, [rsi] (data)
  w.ins(0x4885c9);                         // test rcx, rcx
  w.byte(0x74);int done=w.n;w.byte(0);     // jz done
  w.byte(0xba);w.word(0xedb88320u);        // mov edx, 0xedb88320
  int outer=w.n;
  w.ins(0x0fb63e);                         // movzx edi, byte [rsi]
  w.ins(0x31f8);                           // xor eax, edi
  w.ins(0x41b8);w.word(8);                 // mov r8d, 8
  int inner=w.n;
  w.ins(0x4189c1);                         // mov r9d, eax
  w.ins(0x4183e101);                       // and r9d, 1
  w.ins(0x41f7d9);                         // neg r9d
  w.ins(0x4121d1);                         // and r9d, edx
  w.ins(0xd1e8);                           // shr eax, 1
  w.ins(0x4431c8);                         // xor eax, r9d
  w.ins(0x41ffc8);                         // dec r8d
  w.byte(0x75);w.byte(inner-w.n-1);        // jnz inner
  w.ins(0x4883c608);                       // add rsi, 8
  w.ins(0x48ffc9);                         // dec rcx
  w.byte(0x75);w.byte(outer-w.n-1);        // jnz outer
  w.put(done,w.n-done-1);
  w.ins(0xf7d0);                           // not eax
  w.ins(0x89c0);                           // mov eax, eax (zero-extend)
  w.byte(0x50);break;}
 case MemSha256Blocks:{
  w.ins(0x5e5f);                           // pop rsi (blocks), pop rdi (&state)
  w.ins(0x488b3f);                         // mov rdi, [rdi] (state slice)
  w.ins(0x48837f0808ull);w.require(0x73,BoundsTrap); // cmp qword [rdi+8], 8; jae ok
  w.ins(0x488b5608);                       // mov rdx, [rsi+8] (blocks.len)
  w.ins(0x48c1ea06);                       // shr rdx, 6 (nblocks)
  w.ins(0x4885d2);                         // test rdx, rdx
  w.byte(0x74);int skip=w.n;w.byte(0);     // jz skip
  w.ins(0x488b36);                         // mov rsi, [rsi] (blocks.data)
  w.ins(0x488b3f);                         // mov rdi, [rdi] (state.data)
  w.byte(0xe8);w.word(7);                  // call blob (past push 0 + jmp end)
  w.put(skip,w.n-skip-1);
  w.ins(0x6a00);                           // push 0 (unit)
  w.byte(0xe9);w.word(Sha256BlobLen);      // jmp end
  for(int i=0;i<Sha256BlobLen;i++)w.byte(Sha256Blob[i]);
  break;}
 case MemAesCtrCheck:{
  w.ins(0x415941585a5full);                // pop r9(src), pop r8(iv), pop rdx(rk), pop rdi(&dst)
  w.ins(0x488b3f);                         // mov rdi, [rdi] (dst slice)
  w.ins(0x488b4208);                       // mov rax, [rdx+8] (rk.len)
  w.ins(0x483d);w.word(176);w.byte(0x74);int ok1=w.n;w.byte(0);
  w.ins(0x483d);w.word(208);w.byte(0x74);int ok2=w.n;w.byte(0);
  w.ins(0x483d);w.word(240);w.require(0x74,BoundsTrap);
  w.put(ok1,w.n-ok1-1);w.put(ok2,w.n-ok2-1);
  w.ins(0x4983780810ull);w.require(0x73,BoundsTrap); // iv.len >= 16
  w.ins(0x488b4708);                       // mov rax, [rdi+8] (dst.len)
  w.ins(0x493b4108);w.require(0x73,BoundsTrap); // dst.len >= src.len
  w.ins(0x6a00);break;}                    // push 0 (false)
 default:w.ins(0x0f0b);break;
 }
 return w.n;
}
