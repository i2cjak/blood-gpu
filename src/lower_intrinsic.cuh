#pragma once
#include "lower_buf.cuh"
#include "byte_ops.cuh"
#include "lower_simd.cuh"
#include "mem_ops.cuh"
#include "x86_atomic.cuh"
// Arguments are already on the operand stack. Unsupported names must produce
// diagnostics: intrinsic declarations have no callable body.
template<class L> D __noinline__ void expandIntrinsic(L&l,Decl&d,const int*bound,int x,int bufferKind){
 if(lowerBuf(l,d,x,bufferKind,bound))return;
 if(lowerBytes(l,d,x,bufferKind))return;
 if(lowerSimd(l,d,x))return;
 int n=d.count,*p=d.types,a=n?p[0]:0,b=n>1?p[1]:0,r=d.ret;
 auto&t=l.types;
 if(l.eq(x,"str_push")&&n==2&&a==Str&&b==Str&&r==Unit&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   int old=l.live,rx=l.bind(-1,Str),ra=l.bind(-1,U64);
   l.emit(Store,rx);l.emit(Store,ra);
   l.emit(Load,ra);l.emit(Load,ra);l.emit(LoadInd);
   l.emit(Load,rx);l.emit(Cat);l.emit(StoreInd,Str);l.emit(Push);
   l.live=old;return;
 }
 if(l.eq(x,"volatile_zero_slice")&&n==1&&t.isSlice(a)&&r==Unit&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   int elem=bound?t.subst(t.a(a),bound):t.a(a);
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   l.emit(ByteOp,ByteZero,0);return;
 }
 // Only plain values: in a generic body the size of T is not known, and a pointer stored at a raw
 // address would not keep its record alive.
 if(l.eq(x,"cell_store_at")&&n==2&&a==U64&&r==Unit&&!d.needs&&!d.fallible&&!d.muts){
   int elem=bound?t.subst(b,bound):b;
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   int wb=elem==Bool?1:widthOf(elem);
   l.emit(Push,0,0);l.emit(AtomicOp,AtomicStore,atomicMeta(wb,false,true));return;
 }
 bool unwrap=l.eq(x,"atomic_into_inner"); // the one that takes over its argument
 if(d.needs||d.fallible||d.muts||(unwrap?d.moves>1:d.moves)){l.fail(4,x);return;}
 if(!n){
   if(l.eq(x,"current_tid")&&r==U64){l.emit(MemOp,MemGetTid);return;}
   if(l.eq(x,"rt_tls_addr")&&r==U64){l.emit(MemOp,MemTlsAddr);return;}
   if(l.eq(x,"rt_root_addr")&&r==U64){l.emit(MemOp,MemRootAddr);return;}
   if((l.eq(x,"size_of")||l.eq(x,"align_of"))&&r==U64&&d.generics==1&&bound&&bound[0]){
     int ty=bound[0],sz=-1,al=-1;
     if(ty==Unit){sz=0;al=1;}
     else if(ty==Bool){sz=1;al=1;}
     else if(number(ty)){sz=al=widthOf(ty);}
     else if(t.kind(ty)==Instance){
       int decl=l.nominal(ty);
       if(decl>=0&&l.eq(l.d[decl].name,"Atomic")){
         int inner=t.a(t.b(ty));
         if(inner==Bool){sz=al=1;}
         else if(number(inner)){sz=al=widthOf(inner);}
       }
     }
     if(sz>=0){l.emit(Push,0,(U)(l.eq(x,"size_of")?sz:al));return;}
   }
   l.fail(5,x);return;
 }
 if(l.eq(x,"cell_load_at")&&n==1&&a==U64){
   int elem=bound?t.subst(r,bound):r;
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   int wb=elem==Bool?1:widthOf(elem);
   bool sg=integer(elem)&&isSigned(elem);
   l.emit(Push,0,0);l.emit(AtomicOp,AtomicLoad,atomicMeta(wb,sg,true));return;
 }
 if(l.eq(x,"park_u32")&&n==2&&a==U64&&b==int(Num::U32)&&r==Unit){l.emit(MemOp,MemFutexWait);return;}
 if(l.eq(x,"wake_one_u32")&&n==1&&a==U64&&r==Unit){l.emit(MemOp,MemFutexWake,1);return;}
 if(l.eq(x,"wake_all_u32")&&n==1&&a==U64&&r==Unit){l.emit(MemOp,MemFutexWake,0x7fffffffu);return;}
 if(l.eq(x,"black_box")&&n==1&&a==r)return;
 if(unwrap&&n==1){
   // A narrow store leaves the upper bytes of the word as they were, so read at the cell's width.
   int cell=bound?t.subst(r,bound):r;
   if(cell!=Bool&&!integer(cell)){l.emit(Field,0);return;}
   l.emit(Push,0,0);l.emit(AtomicOp,AtomicLoad,atomicMeta(cell==Bool?1:widthOf(cell),cell!=Bool&&isSigned(cell),false));return;}
 if(l.eq(x,"atomic_fence")&&n==1&&r==Unit){l.emit(MemOp,MemFence);return;}
 if(l.eq(x,"cpu_has")&&n==1&&a==U16&&r==Bool){l.emit(Drop);l.emit(Push,0,0);return;}
 // Width-sized Atomic<T> and raw-address atomic_*_at intrinsics.
 if(l.t[x].len>=7&&l.s[l.t[x].pos]=='a'&&l.s[l.t[x].pos+1]=='t'&&l.s[l.t[x].pos+2]=='o'&&
    l.s[l.t[x].pos+3]=='m'&&l.s[l.t[x].pos+4]=='i'&&l.s[l.t[x].pos+5]=='c'&&l.s[l.t[x].pos+6]=='_'){
   if(l.eq(x,"atomic_addr")&&n==1&&r==U64){
     int ty=bound?t.subst(a,bound):a;
     bool ok=false;
     if(t.kind(ty)==ArrayOf){
       int el=t.a(ty);
       ok=(el==U64||el==I64||el==F64);
     }else{
       int decl=l.nominal(ty);
       if(decl>=0&&l.d[decl].tag==Struct){
         Decl&e=l.d[decl];
         if(t.kind(ty)==Instance&&l.eq(e.name,"Atomic")&&e.count==1){
           int inner=t.a(t.b(ty));
           ok=(inner==Bool||integer(inner)||t.kind(inner)==Param);
         }else if(!e.generics&&e.count==1){
           int f0=e.types[0];
           ok=(f0==Bool||number(f0));
         }else if(!e.generics&&e.count>1){
           ok=true;
           for(int j=0;j<e.count&&ok;j++){
             int fj=e.types[j];
             ok=(fj==U64||fj==I64||fj==F64);
           }
         }
       }
     }
     if(ok){l.emit(MemOp,MemRecordAddr);return;}
     l.fail(5,x);return;
   }
   bool rawAt=l.t[x].len>=10&&l.s[l.t[x].pos+l.t[x].len-3]=='_'&&
              l.s[l.t[x].pos+l.t[x].len-2]=='a'&&l.s[l.t[x].pos+l.t[x].len-1]=='t';
   int sub=-1,need=0;
   if(l.eq(x,rawAt?"atomic_load_at":"atomic_load")){sub=AtomicLoad;need=2;}
   else if(l.eq(x,rawAt?"atomic_store_at":"atomic_store")){sub=AtomicStore;need=3;}
   else if(l.eq(x,rawAt?"atomic_swap_at":"atomic_swap")){sub=AtomicSwap;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_add_at":"atomic_fetch_add")){sub=AtomicFetchAdd;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_sub_at":"atomic_fetch_sub")){sub=AtomicFetchSub;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_and_at":"atomic_fetch_and")){sub=AtomicFetchAnd;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_or_at":"atomic_fetch_or")){sub=AtomicFetchOr;need=3;}
   else if(l.eq(x,rawAt?"atomic_compare_exchange_at":"atomic_compare_exchange")){sub=AtomicCas;need=5;}
   if(sub>=0){
     if(n!=need){l.fail(4,x);return;}
     int elem=d.generics&&bound?bound[0]:(sub==AtomicLoad?r:b);
     if(elem!=Bool&&!integer(elem)){l.fail(4,x);return;}
     int wbytes=elem==Bool?1:widthOf(elem);
     l.emit(AtomicOp,sub,atomicMeta(wbytes,elem!=Bool&&isSigned(elem),rawAt));
     return;
   }
 }
 // Only the runtime's matching raw-address signatures can use these ops.
 // A word-strided [u8] cannot be substituted for a packed byte span.
 if(l.t[x].len>=3&&l.s[l.t[x].pos]=='r'&&l.s[l.t[x].pos+1]=='t'&&l.s[l.t[x].pos+2]=='_'){
   int mem=-1,arity=0,result=Unit,last=U64;
   if(l.eq(x,"rt_alloc")){mem=MemAlloc;arity=1;result=U64;}
   else if(l.eq(x,"rt_free")){mem=MemFree;arity=1;}
   else if(l.eq(x,"rt_load_u8")){mem=MemLoadU8;arity=2;result=Byte;}
   else if(l.eq(x,"rt_load_u64")){mem=MemLoadU64;arity=2;result=U64;}
   else if(l.eq(x,"rt_store_u8")){mem=MemStoreU8;arity=3;last=Byte;}
   else if(l.eq(x,"rt_store_u64")){mem=MemStoreU64;arity=3;}
   else if(l.eq(x,"rt_memcpy")){mem=MemCopy;arity=5;}
   else if(l.eq(x,"rt_memmove")){mem=MemMove;arity=5;}
   else if(l.eq(x,"rt_memcmp")){mem=MemCmp;arity=3;result=I32;}
   else if(l.eq(x,"rt_atomic_load_u64")){mem=MemAtomicLoadU64;arity=2;result=U64;}
   else if(l.eq(x,"rt_atomic_store_u64")){mem=MemAtomicStoreU64;arity=3;}
   else if(l.eq(x,"rt_atomic_add_i64")){mem=MemAtomicAddI64;arity=3;result=last=I64;}
   else if(l.eq(x,"rt_str_from_parts")){mem=MemStrFromParts;arity=3;result=Str;}
   else if(l.eq(x,"rt_str_parts")){
     int q=t.a(r);bool triple=t.kind(r)==TupleOf;
     for(int j=0;j<3;j++){triple&=t.kind(q)==Cons&&t.a(q)==U64;q=t.b(q);}
     if(!triple||q){l.fail(4,x);return;}
     mem=MemStrParts;arity=1;result=r;last=Str;
   }
   else if(l.eq(x,"rt_state_get")&&n==1&&a==Byte&&r==U64){l.emit(MemOp,MemStateGet);return;}
   else if(l.eq(x,"rt_state_set")&&n==2&&a==Byte&&b==U64&&r==Unit){l.emit(MemOp,MemStateSet);return;}
   else if(l.eq(x,"rt_slice_ptr")&&n==1&&t.isSlice(a)&&r==U64){
     int elem=bound?t.subst(t.a(a),bound):t.a(a);
     if(elem==U64||elem==I64||elem==F64){l.emit(MemOp,MemBufDataPtr);return;}
     l.fail(5,x);return;
   }
   else if(l.eq(x,"rt_trap")&&n==2&&a==Byte&&b==U64&&r==Unit){l.emit(MemOp,MemTrap);return;}
   if(mem<0){l.fail(5,x);return;}
   bool valid=n==arity&&result==r&&p[n-1]==last;
   for(int j=0;j<n-1;j++)valid&=p[j]==U64;
   if(!valid){l.fail(4,x);return;}
   l.emit(MemOp,mem);return;
 }
 if(t.isSlice(a)){
   if(l.eq(x,"slice_len")&&n==1&&r==U64){l.emit(BufOp,BufLen);return;}
   if(l.eq(x,"slice_swap")&&n==3&&b==U64&&p[2]==U64&&r==Unit){l.emit(BufOp,BufSwap);return;}
   if(l.eq(x,"str_from_utf8_unchecked")&&n==1&&t.a(a)==Byte&&r==Str){
     l.emit(Dup);l.emit(BufOp,BufLen);l.emit(BufOp,BufIntoStr);return;
   }
 }
 if(a==Str){
   if(l.eq(x,"str_len")&&n==1&&r==U64){l.emit(Length);return;}
   if(l.eq(x,"str_byte")&&n==2&&b==U64&&r==Byte){l.emit(RtOp,RtStrByte);return;}
   if(l.eq(x,"str_concat")&&n==2&&b==Str&&r==Str){l.emit(Cat);return;}
 }
 if(l.eq(x,"str_from_char")&&n==1&&a==U32&&r==Str){l.emit(RtOp,RtStrFromChar);return;}
 if(!number(a)){l.fail(5,x);return;}
 if(n==1&&number(r)){
   if(l.eq(x,"cast")){if(a!=r)l.emit(Convert,a,r);return;}
   if(l.eq(x,"bitcast")&&widthOf(a)==widthOf(r)&&floating(a)!=floating(r)&&
      !isSigned(a)&&!isSigned(r))return;
 }
 int op=-1,count=2;
 if(floating(a)){
   count=1;
   int mode=l.eq(x,a==F32?"f32_floor":"f64_floor")?0:
            l.eq(x,a==F32?"f32_ceil":"f64_ceil")?1:
            l.eq(x,a==F32?"f32_trunc":"f64_trunc")?2:-1;
   if(mode>=0&&n==1&&a==r){l.emit(MemOp,MemFloatRound,mode+(a==F64?4:0));return;}
   if(l.eq(x,a==F32?"f32_abs":"f64_abs"))op=Num::Abs;
   if(l.eq(x,a==F32?"f32_sqrt":"f64_sqrt"))op=Num::Sqrt;
 }else if(l.eq(x,"wrapping_add"))op=Num::WrapAdd;
 else if(l.eq(x,"wrapping_sub"))op=Num::WrapSub;
 else if(l.eq(x,"wrapping_mul"))op=Num::WrapMul;
 else if(l.eq(x,"wrapping_neg")){op=Num::WrapNeg;count=1;}
 else if(l.eq(x,"wrapping_shl"))op=Num::WrapShl;
 else if(l.eq(x,"wrapping_shr"))op=Num::WrapShr;
 else if(l.eq(x,"rotate_left"))op=Num::RotateLeft;
 else if(l.eq(x,"rotate_right"))op=Num::RotateRight;
 else if(!isSigned(a)){
   if(l.eq(x,"mul_hi"))op=Num::MulHi;
   else if(l.eq(x,"carrying_add")){op=Num::CarryingAdd;count=3;}
   else if(l.eq(x,"borrowing_sub")){op=Num::BorrowingSub;count=3;}
   else{
     count=1;
     if(l.eq(x,"leading_zeros"))op=Num::LeadingZeros;
     if(l.eq(x,"trailing_zeros"))op=Num::TrailingZeros;
     if(l.eq(x,"popcount"))op=Num::Popcount;
     if(l.eq(x,"swap_bytes"))op=Num::SwapBytes;
   }
 }
 if(op<0){l.fail(5,x);return;}
 bool valid=n==count&&(n==1||a==b);
 if(count==3){
   int pair=t.a(r),last=t.b(pair);
   valid&=n==3&&p[2]==Bool&&t.kind(r)==TupleOf&&t.a(pair)==a&&t.a(last)==Bool&&!t.b(last);
 }else valid&=r==a;
 if(!valid){l.fail(4,x);return;}
 l.emit(Num::Intrinsic,a,op);
}
