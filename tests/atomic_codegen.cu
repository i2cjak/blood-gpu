// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc --ptxas-options=-v tests/atomic_codegen.cu -o build/atomic_codegen
// Run via: bench/gpu.sh check timeout -s KILL 30 ./build/atomic_codegen
#include "common.cuh"
#include "tree.cuh"
#include "arena.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include "x86_atomic.cuh"
#include <cassert>
#include <cstring>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

struct AtomicWriter : Writer {
 D void render(Job g,Function&h,Op u){
  if(u.op==AtomicOp){n=emitAtomic(*this,u.a,u.val);return;}
  Writer::render(g,h,u);
 }
};

KERNEL void atomicGenerate(Job g){
 int i=blockIdx.x;
 if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!d.code())return;
 using Scan=cub::BlockScan<int,64>;
 __shared__ Scan::TempStorage scratch;
 Function&h=g.f[i];
 AtomicWriter w{{nullptr,0}};w.prologue(h,d.inputs());
 int total=w.n;
 for(int first=0;first<h.no;first+=64){
  int j=first+threadIdx.x,offset,sum;
  w.n=0;if(j<h.no)w.render(g,h,h.ir[j]);
  Scan(scratch).ExclusiveSum(w.n,offset,sum);
  if(j<h.no)h.pc[j]=total+offset;
  total+=sum;
  __syncthreads();
 }
 if(!threadIdx.x)h.pc[h.no]=h.len=total;
}

KERNEL void atomicLayout(Job g){
 if(g.r->error)return;
 int total=Header;
 g.f[0].start=total;
 total+=g.f[0].len;
 if(threadIdx.x==1){
  Writer w{g.out,InitStub};
  w.ins(0x48892425);w.word(Heap);
  w.ins(0x41bf);w.word(Heap+24);
  w.byte(0xb8);w.word(Heap+HeapBytes);
  w.ins(0x48890425);w.word(Heap+8);
  w.byte(0xe8);w.word(g.f[g.r->entry].start-w.n-4);
  w.ins(0x89c7b8);w.word(60);w.ins(0x0f05);
  return;
 }
 if(threadIdx.x)return;
 g.r->bytes=total;
 auto e=(Elf64_Ehdr*)g.out;*e={};
 e->e_ident[0]=127;e->e_ident[1]='E';e->e_ident[2]='L';e->e_ident[3]='F';
 e->e_ident[4]=2;e->e_ident[5]=1;e->e_ident[6]=1;
 e->e_type=ET_EXEC;e->e_machine=EM_X86_64;e->e_version=1;
 e->e_ehsize=sizeof(*e);e->e_phoff=sizeof(*e);e->e_phentsize=sizeof(Elf64_Phdr);e->e_phnum=3;
 e->e_entry=Base+InitStub;
 auto p=(Elf64_Phdr*)(e+1);
 p[0]={PT_LOAD,PF_R|PF_X,0,Base,Base,(U)total,(U)total,4096};
 // Dedicated 4 KiB RtBss page right below Heap (zero-init by kernel, zero overlap with Heap/Slot)
 p[1]={PT_LOAD,PF_R|PF_W,0,Heap-4096,Heap-4096,0,4096+HeapBytes+8*(U)g.r->nf,4096};
 p[2]={PT_GNU_STACK,PF_R|PF_W,0,0,0,0,0,16};
 Writer w{g.out,232};
 w.trapHandler(OverflowTrap,"blood trap: integer_overflow\n");
 w.trapHandler(BoundsTrap,"blood trap: bounds_check\n");
 w.trapHandler(DivideTrap,"blood trap: division_by_zero\n");
 w.trapHandler(HeapTrap,"blood trap: heap_exhaustion\n");
 w.trapHandler(ShiftTrap,"blood trap: shift_out_of_bounds\n");
 w.trapHandler(AssertTrap,"blood trap: assertion_failed\n");
 w.trapHandler(RequiresTrap,"blood trap: precondition_failed\n");
 w.trapHandler(EnsuresTrap,"blood trap: postcondition_failed\n");
 while(w.n<InitStub)w.byte(0);
}

KERNEL void atomicPublish(Job g){
 int i=blockIdx.x;
 if(g.r->error||i>=g.r->nf)return;
 Decl&d=g.d[i];if(!d.code())return;
 Function&h=g.f[i];AtomicWriter w{{g.out+h.start,0}};
 if(!threadIdx.x)w.prologue(h,d.inputs());
 for(int j=threadIdx.x;j<h.no;j+=blockDim.x){w.n=h.pc[j];w.render(g,h,h.ir[j]);}
}

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

int main(){
 Job g{};
 g.r=managed<Report>();g.r->nf=1;
 g.d=managed<Decl>();g.d->tag=Fn;g.d->home=-1;
 g.f=managed<Function>();g.room=131072;g.out=managed<unsigned char>(g.room);
 auto&f=*g.f;f.pc=managed<int>(2048);f.ir=managed<Op>(2047);
 f.nl=4;f.locals=managed<Local>(4);
 f.locals[0].reg=3;f.locals[1].reg=12;f.locals[2].reg=13;f.locals[3].reg=14;
 auto op=[&](int code,int a=0,U val=0){assert(f.no<2047);f.ir[f.no++]={code,a,val};};
 auto push=[&](U x){op(Push,0,x);};
 auto check=[&](U x){push(x);op(Eq,I64);op('*',U64);};
 auto at=[&](int sub,int w,bool s,bool raw){op(AtomicOp,sub,atomicMeta(w,s,raw));};

 push(1); // running ok flag

 // 1. RtBss: rt_state_get/set (slots 0, 17, 255), rt_tls_addr, rt_root_addr
 push(17);op(MemOp,MemStateGet);check(0);
 push(17);push(0x123456789abcdef0ull);op(MemOp,MemStateSet);op(Drop);
 push(17);op(MemOp,MemStateGet);check(0x123456789abcdef0ull);
 push(255);push(99);op(MemOp,MemStateSet);op(Drop);
 push(255);op(MemOp,MemStateGet);check(99);

 // RtTls write/read at TLS_NET_WAKE=368
 op(MemOp,MemTlsAddr);op(Store,0);
 op(Load,0);push(368);op(MemOp,MemLoadU64);check(0);
 op(Load,0);push(368);push(0xcafebabeull);op(MemOp,MemStoreU64);op(Drop);
 op(Load,0);push(368);op(MemOp,MemLoadU64);check(0xcafebabeull);

 // RtRoot: next_unique_id (atomic_fetch_add_at<u64>) & latch_process_seed (atomic_cas_at<u64>)
 op(MemOp,MemRootAddr);op(Store,1);
 op(Load,1);push(1);push(0);at(AtomicFetchAdd,8,false,true);check(0);
 op(Load,1);push(1);push(0);at(AtomicFetchAdd,8,false,true);check(1);
 op(Load,1);push(0);at(AtomicLoad,8,false,true);check(2);
 // CAS on RtRoot+8: 0 -> 0x55 (wins), then 0 -> 0x99 (loses, returns prev=0x55)
 op(Load,1);push(8);op('+',U64);push(0);push(0x55);push(3);push(1);at(AtomicCas,8,false,true);op(Store,2);
 op(Load,2);op(Field,0);check(0);
 op(Load,2);op(Field,1);check(1);
 op(Load,1);push(8);op('+',U64);push(0);push(0x99);push(3);push(1);at(AtomicCas,8,false,true);op(Store,2);
 op(Load,2);op(Field,0);check(0x55);
 op(Load,2);op(Field,1);check(0);

 // 2. Atomic<u8> heap struct [1, 250]: wrapping fetch_add (250+10->4), fetch_sub (4-10->250), and/or/swap
 push(250);op(Pack,1);op(Store,0);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(250);
 op(Load,0);push(10);push(0);at(AtomicFetchAdd,1,false,false);check(250);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(4);
 op(Load,0);push(10);push(0);at(AtomicFetchSub,1,false,false);check(4);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(250);
 op(Load,0);push(0x0f);push(0);at(AtomicFetchAnd,1,false,false);check(250);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(10);
 op(Load,0);push(0x30);push(0);at(AtomicFetchOr,1,false,false);check(10);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(0x3a);
 op(Load,0);push(77);push(0);at(AtomicSwap,1,false,false);check(0x3a);
 op(Load,0);push(0);at(AtomicLoad,1,false,false);check(77);

 // 3. Atomic<i8> signed wrapping: 127 + 1 -> -128 (sign-extended!)
 push(127);op(Pack,1);op(Store,0);
 op(Load,0);push(1);push(0);at(AtomicFetchAdd,1,true,false);check(127);
 op(Load,0);push(0);at(AtomicLoad,1,true,false);check(U(-128));

 // 4. Raw u32 *_at does NOT clobber upper 32 bits of an 8-byte RtRoot slot!
 op(Load,1);push(16);push(0xdeadbeef00000010ull);op(MemOp,MemStoreU64);op(Drop);
 op(Load,1);push(16);op('+',U64);push(5);push(0);at(AtomicFetchAdd,4,false,true);check(0x10);
 op(Load,1);push(16);op(MemOp,MemLoadU64);check(0xdeadbeef00000015ull);

 // 5. Atomic<i16> & Atomic<i32> signed store/load
 push(0);op(Pack,1);op(Store,0);
 op(Load,0);push(U(-500));push(0);at(AtomicStore,2,true,false);op(Drop);
 op(Load,0);push(0);at(AtomicLoad,2,true,false);check(U(-500));
 op(Load,0);push(U(-70000));push(0);at(AtomicStore,4,true,false);op(Drop);
 op(Load,0);push(0);at(AtomicLoad,4,true,false);check(U(-70000));

 op(Not);op(Ret);

 atomicGenerate<<<1,64>>>(g);
 atomicLayout<<<1,256>>>(g);
 atomicPublish<<<1,64>>>(g);
 GPU(cudaDeviceSynchronize());assert(!g.r->error);

 const char*exe="build/atomic_codegen.elf";
 FILE*out=fopen(exe,"wb");assert(out);
 assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));
 assert(!fclose(out));assert(!chmod(exe,0700));
 pid_t child=fork();assert(child>=0);
 if(!child){execl(exe,exe,nullptr);_exit(127);}
 int st=0;assert(waitpid(child,&st,0)==child);
 assert(WIFEXITED(st)&&WEXITSTATUS(st)==0);
 printf("PASS atomic_codegen: RtBss (state/tls/root) + all 8 AtomicOp ops across u8/i8/i16/u32/i32/u64 + *_at!\n");
 return 0;
}
