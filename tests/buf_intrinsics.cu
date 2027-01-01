// Build with the composite-type front end and lower.cuh:
// nvcc -arch=sm_120 -std=c++17 -O2 -Isrc tests/buf_intrinsics.cu -o build/buf_intrinsics
#include "common.cuh"
#include "tree.cuh"
#include "arena.cuh"
#include "lower.cuh"
#include "lower_service.cuh"
#include "lower_fail.cuh"
#include "lower_intrinsic.cuh"
#include <cassert>
#include <cstring>

// Stand in for the parser's unary buf<T> kind with an unused 6-bit key.
// Other types, declarations, local bindings and IR are the compiler's own.
constexpr int TestBufferKind=63;
KERNEL void dispatchBuf(Job g,int element,int*handled){
 Decl&d=*g.d;Function&f=*g.f;
 int handle=g.types.make(TestBufferKind,element);
 auto type=[&](int t){
   if(t=='B')return handle;
   if(t=='E')return element;
   if(t=='S')return g.types.slice(element);
   if(t=='R')return g.types.make(ResultOf,Unit,element);
   return t;
 };
 d.ret=type(d.ret);
 Lower l{g,&f,&d,0,f.scope,0,0};
 for(int j=0;j<d.count;j++){
   d.types[j]=type(d.types[j]);
   l.bind(0,d.types[j],d.muts>>j&1?ByAddress:Alias);
 }
 int bound[MaxFields]={};
 expandIntrinsic(l,d,bound,0,TestBufferKind);*handled=1;
}
template<class T> T* managed(int n=1){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
int main(){
 Job g{};g.d=managed<Decl>();g.r=managed<Report>();g.t=managed<Token>();
 g.s=managed<char>(64);g.f=managed<Function>();g.types=reserveTypes(1024,1,g.r);
 Function&f=*g.f;f.ops=32;f.names=16;f.ir=managed<Op>(32);
 f.locals=managed<Local>(f.names);f.scope=managed<int>(f.names);int*handled=managed<int>();
 auto check=[&](const char*name,int op,int element,int result,unsigned muts,unsigned moves,
                std::initializer_list<int> args){
   strcpy(g.s,name);*g.t={0,int(strlen(name)),Text,0};
   *g.r={};g.r->nt=1;f.no=f.nl=0;
   auto&d=*g.d;d.ret=result;d.muts=muts;d.moves=moves;d.count=0;
   for(int ty:args)d.types[d.count++]=ty;
   dispatchBuf<<<1,1>>>(g,element,handled);GPU(cudaDeviceSynchronize());
   if(op==-1){assert(g.r->error==5&&!f.no);return;}
   assert(*handled);
   if(op==-2){assert(g.r->error==4&&!f.no);return;}
   if(g.r->error)fprintf(stderr,"%s(%d,%d,%d,%d,%d) -> %d: error %d, locals %d\n",name,d.types[0],d.types[1],d.types[2],d.types[3],d.types[4],d.ret,g.r->error,f.nl);
   assert(!g.r->error);
   if(result=='R'){
     assert(f.no==17&&f.ir[8].op==Zero&&f.ir[8].a==14);
     assert(f.ir[13].op==Jump&&f.ir[13].a==16);
     assert(f.ir[16].op==Pack&&f.ir[16].a==2);return;
   }
   if(op>=100){assert(f.no==1&&f.ir[0].op==op);return;}
   int i=0;
   if(muts){
     for(int j=1;j<d.count;j++,i++)assert(f.ir[i].op==Store&&f.ir[i].a==d.count+j-1);
     assert(f.ir[i].op==LoadInd);i++;
     for(int j=d.count-2;j>=0;j--,i++)assert(f.ir[i].op==Load&&f.ir[i].a==d.count+j);
   }
   assert(f.no==i+1&&f.ir[i].op==BufOp&&f.ir[i].a==op);
 };
 check("buf_new",BufNew,Param,'B',0,0,{});
 check("buf_filled",BufFilled,Param,'B',0,2,{U64,'E'});
 check("buf_len",BufLen,Param,U64,0,0,{'B'});
 check("buf_get",BufGet,Param,'E',0,0,{'B',U64});
 check("buf_set",BufSet,Param,Unit,1,4,{'B',U64,'E'});
 check("buf_swap",BufSwap,Param,Unit,1,0,{'B',U64,U64});
 check("buf_push",BufPush,Param,Unit,1,2,{'B','E'});
 check("buf_push_within_cap",BufPush,Param,'R',1,2,{'B','E'});
 check("buf_pop",BufPop,Param,'E',1,0,{'B'});
 check("buf_truncate",BufTruncate,Param,Unit,1,0,{'B',U64});
 check("buf_grow_u8",BufGrowU8,Byte,Unit,1,0,{'B',U64,U64});
 check("buf_grow_u8",BufGrow,Param,Unit,1,0,{'B',U64,U64});
 check("buf_slice",BufSlice,Param,'S',0,0,{'B',U64,U64});
 check("buf_slice_mut",BufSlice,Param,'S',1,0,{'B',U64,U64});
 check("buf_into_str_unchecked",BufIntoStr,Byte,Str,0,1,{'B',U64});
 check("buf_copy_bytes",BufCopyWithin,Param,Unit,1,0,{'B',U64,U64,U64});
 check("buf_copy_bytes",BufCopySlice,Param,Unit,1,0,{'B',U64,'S',U64,U64});
 check("buf_copy_bytes",BufCopyStr,Byte,Unit,1,0,{'B',U64,Str,U64,U64});
 check("str_byte",RtOp,Byte,Byte,0,0,{Str,U64});
 check("cast",Convert,Byte,I64,0,0,{U64});
 check("wrapping_add",Num::Intrinsic,Byte,U64,0,0,{U64,U64});
 check("rotate_left",Num::Intrinsic,Byte,U16,0,0,{U16,U16});
 check("f64_sqrt",Num::Intrinsic,Byte,F64,0,0,{F64});
 check("rt_alloc",MemOp,Byte,U64,0,0,{U64});
 check("rt_memmove",MemOp,Byte,Unit,0,0,{U64,U64,U64,U64,U64});
 check("rt_atomic_add_i64",MemOp,Byte,I64,0,0,{U64,U64,I64});
 check("rt_store_u8",-2,Byte,Unit,0,0,{U64,U64,U64});
 check("rt_trap",MemOp,Byte,Unit,0,0,{Byte,U64});
 check("f32_ceil",MemOp,Byte,F32,0,0,{F32});
 check("buf_unknown",-1,Param,Unit,0,0,{});
 check("buf_push",-2,Param,Unit,0,2,{'B','E'});
 check("buf_get",-2,Param,U64,0,0,{'B',U64});
 check("buf_copy_bytes",-2,U64,Unit,1,0,{'B',U64,Str,U64,U64});
 check("buf_new",-2,Param,U64,0,0,{});
}
