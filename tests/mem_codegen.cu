// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc --ptxas-options=-v tests/mem_codegen.cu -o build/mem_codegen
// Run via: bench/gpu.sh check timeout -s KILL 30 ./build/mem_codegen
#include "common.cuh"
#include "tree.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_trait.cuh"
#include "x86.cuh"
#include <cassert>
#include <cstring>
#include <string>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

template<class T> T* managed(size_t n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}

static U f64Bits(double x){U b;memcpy(&b,&x,8);return b;}
static U f32Bits(float x){unsigned b;memcpy(&b,&x,4);return (U)b;}

struct Prog {
 Job g{};
 std::string src;
 Prog(){
  g.r=managed<Report>();g.r->nf=1;
  g.d=managed<Decl>();g.d->tag=Fn;g.d->owner=-1;
  g.f=managed<Function>();g.room=131072;g.out=managed<unsigned char>(g.room);
  g.f->pc=managed<int>(2048);g.f->ir=managed<Op>(2047);
  g.f->locals=managed<Local>(8);
  g.f->nl=4;
  int regs[4]={3,12,13,14};
  for(int i=0;i<4;i++)g.f->locals[i].reg=regs[i];
 }
 void op(int code,int a=0,U val=0){assert(g.f->no<2047);g.f->ir[g.f->no++]={code,a,val};}
 void push(U x){op(Push,0,x);}
 void mem(int sub,U val=0){op(MemOp,sub,val);}
 void str(const char*s){int pos=(int)src.size(),len=(int)strlen(s);src.append(s,len);op(Bytes,pos,len);}
 void check(U expect,int cmp=Eq){push(expect);op(cmp,I64);op('*',U64);}
 int run(const char*exe,std::string*errOut=nullptr){
  char*ds=managed<char>(src.size()+1);memcpy(ds,src.data(),src.size()+1);g.s=ds;
  generate<<<1,64>>>(g);layout<<<1,256>>>(g);publish<<<1,64>>>(g);
  GPU(cudaDeviceSynchronize());assert(!g.r->error);
  FILE*out=fopen(exe,"wb");assert(out);
  assert(fwrite(g.out,1,g.r->bytes,out)==size_t(g.r->bytes));
  assert(!fclose(out));assert(!chmod(exe,0700));
  int fd[2];assert(!pipe(fd));
  pid_t child=fork();assert(child>=0);
  if(!child){close(fd[0]);dup2(fd[1],2);close(fd[1]);execl(exe,exe,nullptr);_exit(127);}
  close(fd[1]);
  std::string err;char buf[256];
  for(;;){ssize_t k=read(fd[0],buf,sizeof(buf));if(k<=0)break;err.append(buf,k);}
  close(fd[0]);
  int st=0;assert(waitpid(child,&st,0)==child);
  assert(WIFEXITED(st));
  if(errOut)*errOut=err;
  return WEXITSTATUS(st);
 }
};

static void testMemOps(){
 Prog p;
 p.push(1); // ok flag

 // 1. rt_alloc + rt_store/load u8 & u64 + rt_free
 p.str("a");p.str("bc");p.op(Cat);p.op(Drop); // odd heap offset
 p.push(64);p.mem(MemAlloc);p.op(Store,0);
 p.op(Load,0);p.push(7);p.op('&',U64);p.check(0);
 p.push(64);p.mem(MemAlloc);p.op(Store,1);
 p.op(Load,0);p.push(0);p.push(0x1122334455667788ull);p.mem(MemStoreU64);p.op(Drop);
 p.op(Load,0);p.push(0);p.mem(MemLoadU64);p.check(0x1122334455667788ull);
 p.op(Load,0);p.push(0);p.mem(MemLoadU8);p.check(0x88);
 p.op(Load,0);p.push(7);p.mem(MemLoadU8);p.check(0x11);
 p.op(Load,0);p.push(10);p.push('A');p.mem(MemStoreU8);p.op(Drop);
 p.op(Load,0);p.push(10);p.mem(MemLoadU8);p.check('A');

 // 2. rt_memcpy + rt_memcmp (equal, less, greater)
 p.op(Load,1);p.push(0);p.op(Load,0);p.push(0);p.push(8);p.mem(MemCopy);p.op(Drop);
 p.op(Load,0);p.op(Load,1);p.push(8);p.mem(MemCmp);p.check(0);
 p.op(Load,1);p.push(0);p.push(0x90);p.mem(MemStoreU8);p.op(Drop);
 p.op(Load,0);p.op(Load,1);p.push(8);p.mem(MemCmp);p.check(0,'<');
 p.op(Load,1);p.op(Load,0);p.push(8);p.mem(MemCmp);p.check(0,'>');

 // 3. rt_memmove overlapping forward (dst > src) and backward (dst < src)
 // Write "ABCDEF" at buf0[16..21], memmove buf0[18..23] <- buf0[16..21] => "ABABCDEF"
 for(int i=0;i<6;i++){p.op(Load,0);p.push(16+i);p.push('A'+i);p.mem(MemStoreU8);p.op(Drop);}
 p.op(Load,0);p.push(18);p.op(Load,0);p.push(16);p.push(6);p.mem(MemMove);p.op(Drop);
 p.op(Load,0);p.push(18);p.mem(MemLoadU8);p.check('A');
 p.op(Load,0);p.push(23);p.mem(MemLoadU8);p.check('F');
 // Overlap backward: buf0[16..21] <- buf0[18..23] => "ABCDEF"
 p.op(Load,0);p.push(16);p.op(Load,0);p.push(18);p.push(6);p.mem(MemMove);p.op(Drop);
 p.op(Load,0);p.push(16);p.mem(MemLoadU8);p.check('A');
 p.op(Load,0);p.push(21);p.mem(MemLoadU8);p.check('F');

 // 4. Atomic load/store/add
 p.op(Load,0);p.push(32);p.push(100);p.mem(MemAtomicStoreU64);p.op(Drop);
 p.op(Load,0);p.push(32);p.mem(MemAtomicLoadU64);p.check(100);
 p.op(Load,0);p.push(32);p.push(U(-25));p.mem(MemAtomicAddI64);p.check(100); // returns old
 p.op(Load,0);p.push(32);p.mem(MemAtomicLoadU64);p.check(75);

 // 5. rt_str_parts + rt_str_from_parts + rt_slice_ptr
 p.str("hello!");p.op(Store,2);
 p.op(Load,2);p.mem(MemStrParts);p.op(Store,3);
 p.op(Load,3);p.op(Field,1);p.check(6); // len == 6
 p.op(Load,3);p.op(Field,0);p.push(0);p.mem(MemLoadU8);p.check('h');
 p.op(Load,3);p.op(Field,0);p.push(5);p.mem(MemLoadU8);p.check('!');
 // Reconstruct str from parts
 p.op(Load,3);p.op(Field,0);p.op(Load,3);p.op(Field,1);p.op(Load,3);p.op(Field,2);
 p.mem(MemStrFromParts);p.op(Store,3);
 p.op(Load,3);p.op(Length);p.check(6);
 p.op(Load,3);p.mem(MemSlicePtr);p.push(4);p.mem(MemLoadU8);p.check('o');

 // SSO lengths including embedded NUL, both word boundaries and byte 22.
 for(unsigned n=0;n<=23;n++){
  U words[3]={};
  for(unsigned i=0;i<n;i++)words[i/8]|=U(i==4?0:65+i)<<(8*(i%8));
  words[2]|=U(128+n)<<56;
  for(U v:words)p.push(v);
  p.mem(MemStrFromParts);p.op(Store,3);
  p.op(Load,3);p.op(Length);p.check(n);
  for(unsigned i=0;i<(n+7)/8;i++){
   p.op(Load,3);p.mem(MemSlicePtr);p.push(8*i);p.mem(MemLoadU64);
   U mask=n>=8*i+8?~U(0):(U(1)<<(8*(n-8*i)))-1;
   p.push(mask);p.op('&',U64);p.check(words[i]&mask);
  }
 }
 p.op(Load,2);p.mem(MemSlicePtr);p.push(6);p.push(0xb000000000000000ull);
 p.mem(MemStrFromParts);p.op(Store,3);p.op(Load,3);p.op(Length);p.check(6);
 p.op(Load,3);p.mem(MemSlicePtr);p.push(5);p.mem(MemLoadU8);p.check('!');

 // 6. Little-endian store/load on byte slice (allocate 16-byte Blood str/slice)
 p.str("0123456789abcdef");p.op(Store,2);
 // Make a writable copy on heap via rt_str_from_parts
 p.op(Load,2);p.mem(MemSlicePtr);p.push(16);p.push(16);p.mem(MemStrFromParts);p.op(Store,2);
 p.op(Load,2);p.push(0);p.push(0x1234);p.mem(MemStoreU16Le);p.op(Drop);
 p.op(Load,2);p.push(2);p.push(0xdeadbeefu);p.mem(MemStoreU32Le);p.op(Drop);
 p.op(Load,2);p.push(8);p.push(0x0102030405060708ull);p.mem(MemStoreU64Le);p.op(Drop);
 p.op(Load,2);p.push(2);p.mem(MemLoadU32Le);p.check(0xdeadbeefu);
 p.op(Load,2);p.push(8);p.mem(MemLoadU64Le);p.check(0x0102030405060708ull);

 // 7. MemBufDataPtr on {data, len, cap} descriptor
 p.op(Load,0);p.push(48);p.push(0xfeedfacecafebeefull);p.mem(MemStoreU64);p.op(Drop);
 p.op(Load,0);p.push(48);p.op('+',U64);p.mem(MemBufDataPtr);p.check(0xfeedfacecafebeefull);

 // 8. SSE4.1 float rounding (f32 + f64 floor/ceil/trunc)
 p.push(f32Bits(-2.3f));p.mem(MemFloatRound,0);p.check(f32Bits(-3.0f)); // f32_floor
 p.push(f32Bits(-2.3f));p.mem(MemFloatRound,1);p.check(f32Bits(-2.0f)); // f32_ceil
 p.push(f32Bits(-2.7f));p.mem(MemFloatRound,2);p.check(f32Bits(-2.0f)); // f32_trunc
 p.push(f64Bits(2.3));p.mem(MemFloatRound,4);p.check(f64Bits(2.0));     // f64_floor
 p.push(f64Bits(2.3));p.mem(MemFloatRound,5);p.check(f64Bits(3.0));     // f64_ceil
 p.push(f64Bits(-2.9));p.mem(MemFloatRound,6);p.check(f64Bits(-2.0));   // f64_trunc

 p.op(Load,0);p.mem(MemFree);p.op(Drop);
 p.op(Not);p.op(Ret);
 int rc=p.run("build/mem_ops.elf");
 assert(rc==0);
 printf("PASS testMemOps (alloc/load/store/memcpy/memmove/memcmp/atomic/str_parts/le_ops/f32+f64_round)\n");
}

static void testMemBoundsTrap(){
 Prog p;
 p.str("1234");p.op(Store,0);
 p.op(Load,0);p.push(2);p.mem(MemLoadU32Le); // at=2, width=4 > len=4 -> BoundsTrap!
 p.op(Ret);
 std::string err;
 int rc=p.run("build/mem_bounds.elf",&err);
 assert(rc==101&&err.find("bounds_check")!=std::string::npos);
 printf("PASS testMemBoundsTrap (rc=101, bounds_check)\n");
}

int main(){
 testMemOps();
 testMemBoundsTrap();
 for(int mode=0;mode<6;mode++){
  Prog p;
  if(mode==0){p.push(~0ull);p.mem(MemAlloc);}
  if(mode==1){p.push(0);p.push(~0ull);p.push(~0ull);p.mem(MemStrFromParts);}
  if(mode>=4){p.push(0);p.push(0);p.push(mode==4?0x9800000000000000ull:0x9f00000000000000ull);p.mem(MemStrFromParts);}
  else if(mode>=2){p.push(mode==2?0x89:15);p.push(0);p.mem(MemTrap);}
  p.op(Ret);
  std::string err;
  int rc=p.run("build/mem_trap.elf",&err);
  assert(rc==101);
  assert(err.find(mode>=4?"bounds_check":mode<2?"heap_exhaustion":mode==2?"assertion_failed":"buffer_copy_budget_exceeded")!=std::string::npos);
 }
 printf("ALL mem_codegen tests PASSED!\n");
 return 0;
}
