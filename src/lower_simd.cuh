#pragma once
#include "simd_ops.cuh"

// Out-of-line SIMD lowering for simd<T, N> (nbytes=8|16|32|64) and immediate-mask simd<bool, N>.
// Uses dst=0 heap path so function/loop region release reclaims temporaries automatically.

template<class L> D __noinline__ bool lowerSimd(L&l,Decl&d,int token){
 if(l.k(token)!=Text||l.t[token].len<6)return false;
 auto&t=l.types;
 int n=d.count,*p=d.types.near,r=d.ret;
 const char*z=l.s+l.t[token].pos;
 bool isSimdPrefix=(z[0]=='s'&&z[1]=='i'&&z[2]=='m'&&z[3]=='d'&&z[4]=='_');
 bool isSimdRot=!isSimdPrefix&&n==2&&t.kind(p[0])==SimdOf&&(l.eq(token,"rotate_left")||l.eq(token,"rotate_right"));
 if(!isSimdPrefix&&!isSimdRot)return false;

 int vty=t.kind(r)==SimdOf?r:(n&&t.kind(p[0])==SimdOf?p[0]:0);
 int elem=vty?t.a(vty):0,lanes=vty?t.b(vty):0;
 int eb=elem==Bool?1:number(elem)?widthOf(elem):0;
 int nbytes=eb*lanes;
 if(!vty||!eb||(nbytes!=4&&nbytes!=8&&nbytes!=16&&nbytes!=32&&nbytes!=64&&!(elem==Bool&&nbytes==2))){l.fail(5,token);return true;}
 if(d.needs||d.fallible){l.fail(4,token);return true;}
 U meta=simdMeta(nbytes,eb,isSigned(elem),floating(elem));

 // simd<bool, N> is held as an immediate bitmask in the low N bits of a u64.
 if(elem==Bool){
  U full=lanes==64?~0ull:((1ull<<lanes)-1ull);
  if(l.eq(token,"simd_bitmask")||l.eq(token,"simd_movemask")){
   if(n!=1||(r!=U32&&r!=U64)||d.muts){l.fail(4,token);return true;}
   return true;
  }
  if(l.eq(token,"simd_splat")){
   if(n!=1||p[0]!=Bool||r!=vty||d.muts){l.fail(4,token);return true;}
   l.put(Push,0,full);l.put(Num::Intrinsic,U64,Num::WrapMul);return true;
  }
  if(l.eq(token,"simd_from_array")){
   if(n!=1||!t.isArray(p[0])||t.a(p[0])!=Bool||t.b(p[0])!=lanes||r!=vty||d.muts){l.fail(4,token);return true;}
   l.put(Push,0,0);l.put(SimdOp,SimdFromArray,meta);
   l.put(Push,0,0);l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);
   l.put(SimdOp,SimdEq,meta);l.put(Push,0,full);l.put('^',U64);return true;
  }
  if(l.eq(token,"simd_to_array")){
   if(n!=1||p[0]!=vty||!t.isArray(r)||t.a(r)!=Bool||t.b(r)!=lanes||d.muts){l.fail(4,token);return true;}
   l.put(Push,0,1);l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);
   l.put(Push,0,0);l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);
   l.put(Push,0,0);l.put(SimdOp,SimdSelect,meta);
   l.put(SimdOp,SimdToArray,meta);return true;
  }
  if(l.eq(token,"simd_lane")){
   if(n!=2||p[0]!=vty||p[1]!=U64||r!=Bool||d.muts){l.fail(4,token);return true;}
   int old=l.live,idx=l.bind(-1,U64);l.put(Store,idx);
   l.put(Push,0,1);l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);
   l.put(Push,0,0);l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);
   l.put(Push,0,0);l.put(SimdOp,SimdSelect,meta);
   l.put(Load,idx);l.put(SimdOp,SimdLane,meta);l.live=old;return true;
  }
  l.fail(5,token);return true;
 }

 if(isSimdRot){
  if((eb!=4&&eb!=8)||floating(elem)||(p[1]!=U32&&p[1]!=U64)||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,l.eq(token,"rotate_left")?SimdRotl:SimdRotr,meta);return true;
 }
 if(l.eq(token,"simd_splat")){
  if(n!=1||p[0]!=elem||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdSplat,meta);return true;
 }
 if(l.eq(token,"simd_load")||l.eq(token,"simd_load_slice")){
  if(n!=2||!t.isSlice(p[0])||p[1]!=U64||r!=vty||d.muts){l.fail(4,token);return true;}
  int se=t.a(p[0]);
  U loadMeta=meta;
  if(se!=elem){
   if(l.eq(token,"simd_load")&&se==Byte)loadMeta=simdMeta(nbytes,1,false,false);
   else{l.fail(4,token);return true;}
  }
  l.put(Push,0,0);l.put(SimdOp,SimdLoad,loadMeta);return true;
 }
 if(l.eq(token,"simd_store")||l.eq(token,"simd_store_slice")){
  if(n!=3||p[0]!=vty||!t.isSlice(p[1])||p[2]!=U64||r!=Unit){l.fail(4,token);return true;}
  int se=t.a(p[1]);
  U storeMeta=meta;
  if(se!=elem){
   if(l.eq(token,"simd_store")&&se==Byte)storeMeta=simdMeta(nbytes,1,false,false);
   else{l.fail(4,token);return true;}
  }
  if(d.muts&2){
   int lat=l.bind(-1,U64);l.put(Store,lat);l.put(LoadInd);l.put(Load,lat);
  }
  l.put(SimdOp,SimdStore,storeMeta);return true;
 }
 if(l.eq(token,"simd_select")){
  int mty=t.make(SimdOf,Bool,lanes);
  if(n!=3||p[0]!=mty||p[1]!=vty||p[2]!=vty||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdSelect,meta);return true;
 }
 if(l.eq(token,"simd_to_array")){
  if(n!=1||p[0]!=vty||!t.isArray(r)||t.a(r)!=elem||t.b(r)!=lanes||d.muts){l.fail(4,token);return true;}
  l.put(SimdOp,SimdToArray,meta);return true;
 }
 if(l.eq(token,"simd_from_array")){
  if(n!=1||!t.isArray(p[0])||t.a(p[0])!=elem||t.b(p[0])!=lanes||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdFromArray,meta);return true;
 }
 if(l.eq(token,"simd_lane")){
  if(n!=2||p[0]!=vty||p[1]!=U64||r!=elem||d.muts){l.fail(4,token);return true;}
  l.put(SimdOp,SimdLane,meta);return true;
 }
 if(l.eq(token,"simd_swizzle")){
  if(n!=2||eb!=1||p[0]!=vty||p[1]!=vty||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdSwizzle,meta);return true;
 }
 if(l.eq(token,"simd_alignr")){
  if(n!=3||eb!=1||p[0]!=vty||p[1]!=vty||p[2]!=U32||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdAlignr,meta);return true;
 }
 if(l.eq(token,"simd_widen_u8")){
  if(n!=1||elem!=I16||lanes!=16||t.kind(p[0])!=SimdOf||t.a(p[0])!=Byte||t.b(p[0])!=16||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdWidenU8,meta);return true;
 }
 if(l.eq(token,"simd_sat_add")||l.eq(token,"simd_sat_sub")){
  if(n!=2||(eb!=1&&eb!=2)||nbytes<16||p[0]!=vty||p[1]!=vty||r!=vty||d.muts){l.fail(5,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,l.eq(token,"simd_sat_add")?SimdSatAdd:SimdSatSub,meta);return true;
 }
 if(l.eq(token,"simd_reduce_add")){
  if(n!=1||p[0]!=vty||r!=elem||d.muts){l.fail(4,token);return true;}
  l.put(SimdOp,SimdReduceAdd,meta);return true;
 }
 if(l.eq(token,"simd_popcount")){
  if(n!=1||floating(elem)||p[0]!=vty||r!=vty||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdPopcount,meta);return true;
 }
 if(l.eq(token,"simd_fma")){
  if(n!=3||!floating(elem)||p[0]!=vty||p[1]!=vty||p[2]!=vty||r!=vty||d.muts){l.fail(4,token);return true;}
  if(elem==F16){l.put(Push,0,0);l.put(SimdOp,SimdFma,meta);return true;}
  int old=l.live,rc=l.bind(-1,vty);
  l.put(Store,rc);l.put(Push,0,0);l.put(SimdOp,SimdMul,meta);
  l.put(Load,rc);l.put(Push,0,0);l.put(SimdOp,SimdAddU8,meta);
  l.live=old;return true;
 }
 if(l.eq(token,"simd_madd")){
  if(n!=2||elem!=I32||(lanes!=4&&lanes!=8)||t.kind(p[0])!=SimdOf||t.a(p[0])!=I16||t.b(p[0])!=lanes*2||p[1]!=p[0]||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdMadd,meta);return true;
 }
 if(l.eq(token,"simd_sdot")){
  if(n!=3||elem!=I32||lanes!=4||p[0]!=vty||t.kind(p[1])!=SimdOf||t.a(p[1])!=I8||t.b(p[1])!=16||p[2]!=p[1]||d.muts){l.fail(4,token);return true;}
  l.put(Push,0,0);l.put(SimdOp,SimdSdot,meta);return true;
 }
 if(l.eq(token,"simd_bitmask")||l.eq(token,"simd_movemask")){
  if(n!=1||elem!=Bool||(r!=U32&&r!=U64)||d.muts){l.fail(4,token);return true;}
  return true;
 }
 l.fail(5,token);return true;
}

template<class L> D __noinline__ int simdMethod(L&l,int ty,int name,int a){
 int elem=l.types.a(ty),lanes=l.types.b(ty);
 if(elem==Bool&&!a){
  if(l.eq(name,"bitmask"))return lanes==64?U64:U32;
  if(l.eq(name,"any")){l.emit(Push,0,0);l.emit(Ne,U64);return Bool;}
  if(l.eq(name,"all")){
   U full=lanes==64?~0ull:((1ull<<lanes)-1ull);
   l.emit(Push,0,full);l.emit(Eq,U64);return Bool;}
 }
 if(elem!=Bool&&!a){
  int eb=number(elem)?widthOf(elem):0,nbytes=eb*lanes;
  if(eb&&(nbytes==4||nbytes==8||nbytes==16||nbytes==32||nbytes==64)){
   U meta=simdMeta(nbytes,eb,isSigned(elem),floating(elem));
   if(l.eq(name,"reduce_add")){l.emit(SimdOp,SimdReduceAdd,meta);return elem;}
   if(l.eq(name,"popcount")&&!floating(elem)){l.emit(Push,0,0);l.emit(SimdOp,SimdPopcount,meta);return ty;}
  }
 }
 if(elem!=Bool&&a&&!l.node(a).next){
  int eb=number(elem)?widthOf(elem):0,nbytes=eb*lanes;
  if(eb&&(nbytes==4||nbytes==8||nbytes==16||nbytes==32||nbytes==64)){
   U meta=simdMeta(nbytes,eb,isSigned(elem),floating(elem));
   if(l.eq(name,"lane")){l.lower(a,U64);l.emit(SimdOp,SimdLane,meta);return elem;}
   if(l.eq(name,"swizzle")&&elem==Byte){l.lower(a,ty);l.emit(Push,0,0);l.emit(SimdOp,SimdSwizzle,meta);return ty;}
   if(l.eq(name,"madd")&&elem==I16&&(lanes==8||lanes==16)){
    int rty=l.types.make(SimdOf,I32,lanes/2);
    l.lower(a,ty);l.emit(Push,0,0);l.emit(SimdOp,SimdMadd,simdMeta(nbytes,4,true,false));return rty;
   }
  }
 }
 return 0;
}

template<class L> D __noinline__ int simdBuiltin(L&l,int ty,int name){
 int elem=l.types.a(ty),lanes=l.types.b(ty);
 static constexpr const char*elems[]={"bool","u8","u64","i64","u16","u32","i8","i16","i32","f32","f64"};
 const char*s=elem>=Bool&&elem<=I64?elems[elem-Bool]:elem>=U16&&elem<=F64?elems[elem-U16+4]:elem==F16?"f16":nullptr;
 if(!s||lanes<2||lanes>64)return -1;
 U space=14695981039346656037ull;
 for(const char*q="std.simd.";*q;q++)space=(space^(unsigned char)*q)*1099511628211ull;
 for(const char*q=s;*q;q++)space=(space^(unsigned char)*q)*1099511628211ull;
 space=(space^(unsigned char)'x')*1099511628211ull;
 if(lanes>=10)space=(space^(unsigned char)('0'+lanes/10))*1099511628211ull;
 space=(space^(unsigned char)('0'+lanes%10))*1099511628211ull;
 int f=l.entry(name,0,space);
 return f>=0&&!(f<l.base&&l.d[f].failure)&&!(l.d[f].flags&Priv)&&l.d[f].tag==Fn&&l.d[f].count>=1&&l.d[f].types[0]==ty?f:-1;
}

// The number or bool on top of the stack -> a vector ty with it in every lane.
template<class L> D __noinline__ void simdSpread(L&l,int ty){
 int elem=l.types.a(ty),lanes=l.types.b(ty);
 if(elem==Bool){l.emit(Push,0,lanes==64?~0ull:(1ull<<lanes)-1ull);l.emit('*',U64);return;}
 int eb=widthOf(elem);l.emit(Push,0,0);l.emit(SimdOp,SimdSplat,simdMeta(eb*lanes,eb,isSigned(elem),floating(elem)));}
// An operation on the vector ty, which is on the stack. Without rhsNode its right operand is there too.
template<class L> D __noinline__ int simdOperation(L&l,int op,int ty,int rhsNode,int x){
 int elem=l.types.a(ty),lanes=l.types.b(ty);
 int eb=elem==Bool?1:number(elem)?widthOf(elem):0;
 int nbytes=eb*lanes;
 U meta=simdMeta(nbytes,eb,isSigned(elem),floating(elem));
 U checked=floating(elem)||l.self->flags&Wraps?meta:meta|SimdChecked;
 U full=lanes==64?~0ull:((1ull<<lanes)-1ull);
 if(op==Neg){
  if(!floating(elem)&&!isSigned(elem)){l.fail(4,x);return Bottom;}
  if(nbytes!=4&&nbytes!=8&&nbytes!=16&&nbytes!=32&&nbytes!=64){l.fail(5,x);return Bottom;}
  l.emit(Push,0,0);l.emit(SimdOp,SimdNeg,checked);return ty;
 }
 if(op==Not){
  if(elem!=Bool){l.fail(4,x);return Bottom;}
  l.emit(Push,0,full);l.emit('^',U64);return ty;
 }
 if(op=='~'){
  if(elem==Bool||floating(elem)){l.fail(4,x);return Bottom;}
  if(nbytes!=4&&nbytes!=8&&nbytes!=16&&nbytes!=32&&nbytes!=64){l.fail(5,x);return Bottom;}
  l.emit(Push,0,0);l.emit(SimdOp,SimdNot,meta);return ty;
 }
 int start=l.h->no,rty=rhsNode?l.under(l.lower(rhsNode,elem!=Bool&&l.bare(rhsNode)?elem:0)):ty;
 // Numbers without a type, as in v / (1 + 1), are lowered again with that of the lanes, for checkDivisor.
 if(loose(rty)&&elem!=Bool){l.h->no=start;rty=l.under(l.lower(rhsNode,elem));}
 if(rty!=ty){
  if(l.types.kind(rty)==SimdOf||!l.agree(elem,rty)){l.fail(4,x);return Bottom;}
  if(op=='/'||op=='%')l.checkDivisor(rhsNode,elem,x);
  simdSpread(l,ty);
 }
 if(elem==Bool){
  if(op=='|'||op=='&'||op=='^'){l.emit(op,U64);return ty;}
  if(op==Eq||op==Ne){l.emit(op,U64);return Bool;}
  l.fail(4,x);return Bottom;
 }
 int mty=l.types.make(SimdOf,Bool,lanes);
 if(op==Eq){l.emit(SimdOp,SimdEq,meta);return mty;}
 if(op==Ne){l.emit(SimdOp,SimdEq,meta);l.emit(Push,0,full);l.emit('^',U64);return mty;}
 if(op=='<'){l.emit(SimdOp,SimdLtU8,meta);return mty;}
 if(op==Ge&&!floating(elem)){l.emit(SimdOp,SimdLtU8,meta);l.emit(Push,0,full);l.emit('^',U64);return mty;}
 if(op=='>'||(op==Le&&!floating(elem))){
  int rb=l.bind(-1,ty),ra=l.bind(-1,ty);l.emit(Store,rb);l.emit(Store,ra);
  l.emit(Load,rb);l.emit(Load,ra);l.emit(SimdOp,SimdLtU8,meta);
  if(op==Le){l.emit(Push,0,full);l.emit('^',U64);}
  return mty;}
 if(op==Le||op==Ge){ // floats: neither holds beside a NaN
  int rb=l.bind(-1,ty),ra=l.bind(-1,ty);l.emit(Store,rb);l.emit(Store,ra);
  l.emit(Load,op==Le?ra:rb);l.emit(Load,op==Le?rb:ra);l.emit(SimdOp,SimdLtU8,meta);
  l.emit(Load,ra);l.emit(Load,rb);l.emit(SimdOp,SimdEq,meta);l.emit('|',U64);return mty;}
 if(op=='+'){l.emit(Push,0,0);l.emit(SimdOp,SimdAddU8,checked);return ty;}
 if(op=='-'){l.emit(Push,0,0);l.emit(SimdOp,SimdSub,checked);return ty;}
 if(op=='*'){l.emit(Push,0,0);l.emit(SimdOp,SimdMul,checked);return ty;}
 if((op=='/'||op=='%')&&floating(elem)){l.emit(Push,0,0);l.emit(SimdOp,op=='/'?SimdDiv:SimdRem,meta);return ty;}
 if(!floating(elem)){
  if(op=='/'||op=='%'){l.emit(Push,0,0);l.emit(SimdOp,op=='/'?SimdDiv:SimdRem,meta);return ty;}
  if(op=='|'){l.emit(Push,0,0);l.emit(SimdOp,SimdBitOr,meta);return ty;}
  if(op=='^'){l.emit(Push,0,0);l.emit(SimdOp,SimdBitXor,meta);return ty;}
  if(op=='&'){l.emit(Push,0,0);l.emit(SimdOp,SimdBitAnd,meta);return ty;}
  if(op==Num::Shl){l.emit(Push,0,0);l.emit(SimdOp,SimdShl,checked);return ty;}
  if(op==Num::Shr){l.emit(Push,0,0);l.emit(SimdOp,SimdShr,checked);return ty;}
 }
 l.fail(4,x);return Bottom;
}
// number op vector: the left value has type left, the vector ty lies above it.
template<class L> D __noinline__ int simdNumberLeft(L&l,int op,int left,int ty,int x){
 int elem=l.types.a(ty);
 if(l.types.kind(left)==SimdOf||!l.agree(elem,left)){l.fail(4,x);return Bottom;}
 int old=l.live,right=l.bind(-1,ty);l.emit(Store,right);simdSpread(l,ty);l.emit(Load,right);l.live=old;
 return simdOperation(l,op,ty,0,x);}
