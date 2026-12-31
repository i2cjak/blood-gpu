#pragma once
#include "buf_ops.cuh"
// Called after argument evaluation. token is the Text between the quotes in
// @intrinsic("buf_..."). bufferKind is the parser's unary buf<T> type kind.
// False leaves an unknown intrinsic for the next family or a diagnostic.
template<class L> D __noinline__ bool lowerBuf(L&l,Decl&d,int token,int bufferKind,const int*bound){
 auto&t=l.types;
 int n=d.count,*p=d.types.near;
 if(l.k(token)!=Text||l.t[token].len<5)return false;
 const char*z=l.s+l.t[token].pos;
 if(z[0]!='b'||z[1]!='u'||z[2]!='f'||z[3]!='_')return false;
 int b=n?p[0]:d.ret;
 bool filled=l.eq(token,"buf_filled");
 if(filled)b=d.ret;
 int elem=t.a(b),op=-1;
 bool ok=bufferKind>0&&t.kind(b)==bufferKind&&elem&&!d.fallible&&!d.needs;
 int result=Unit;unsigned muts=0,moves=0;
 if(l.eq(token,"buf_new")){op=BufNew;ok&=n==0;result=b;}
 else if(filled){op=BufFilled;ok&=n==2&&p[0]==U64&&p[1]==elem;moves=2;result=b;}
 else if(l.eq(token,"buf_len")){op=BufLen;ok&=n==1;result=U64;}
 else if(l.eq(token,"buf_get")){op=BufGet;ok&=n==2&&p[1]==U64;result=elem;}
 else if(l.eq(token,"buf_set")){op=BufSet;ok&=n==3&&p[1]==U64&&p[2]==elem;muts=1;moves=4;}
 else if(l.eq(token,"buf_swap")){op=BufSwap;ok&=n==3&&p[1]==U64&&p[2]==U64;muts=1;}
 else if(l.eq(token,"buf_push")||l.eq(token,"buf_push_within_cap")){
   op=BufPush;ok&=n==2&&p[1]==elem;muts=1;moves=2;
   if(l.eq(token,"buf_push_within_cap")){
     result=d.ret;ok&=t.kind(result)==ResultOf&&t.a(result)==Unit&&t.b(result)==elem;
   }
 }
 else if(l.eq(token,"buf_pop")){op=BufPop;ok&=n==1;muts=1;result=elem;}
 else if(l.eq(token,"buf_drop_from")){op=BufDropFrom;ok&=n==2&&p[1]==U64;moves=1;}
 else if(l.eq(token,"buf_truncate")){op=BufTruncate;ok&=n==2&&p[1]==U64;muts=1;}
 else if(l.eq(token,"buf_grow_u8")){
   op=t.subst(elem,bound)==Byte?BufGrowU8:BufGrow;ok&=n==3&&p[1]==U64&&p[2]==U64;muts=1;
 }
 else if(l.eq(token,"buf_slice")||l.eq(token,"buf_slice_mut")){
   result=d.ret;op=BufSlice;muts=l.eq(token,"buf_slice_mut");
   ok&=n==3&&p[1]==U64&&p[2]==U64&&t.isSlice(result)&&t.a(result)==elem;
 }
 else if(l.eq(token,"buf_into_str_unchecked")){
   op=BufIntoStr;ok&=elem==Byte&&n==2&&p[1]==U64;result=Str;moves=1;
 }
 else if(l.eq(token,"buf_copy_bytes")){
   muts=1;ok&=(n==4||n==5)&&p[1]==U64&&p[n-2]==U64&&p[n-1]==U64;
   if(n==4)op=BufCopyWithin;
   else if(n==5&&p[2]==Str){op=BufCopyStr;ok&=elem==Byte;}
   else{op=BufCopySlice;ok&=n==5&&t.isSlice(p[2])&&t.a(p[2])==elem;}
 }
 else return false;
 if(!ok||d.muts!=muts||d.moves!=moves||d.ret!=result){l.fail(4,token);return true;}
 // A mut argument is an address below the remaining arguments. Save those
 // arguments once so their evaluation order and side effects are preserved.
 if(muts){
   int old=l.live,first=l.h->nl;
   for(int j=n-1;j>0;j--)l.emit(Store,l.bind(-1,p[j]));
   l.emit(LoadInd);
   if(op==BufPush&&result!=Unit){
     // Result<(),T> = Ok(()) | Err(item). Offsets 8 and 16 hold len/cap.
     int handle=l.bind(-1,b);l.emit(Store,handle);
     l.emit(Load,handle);l.emit(BufOp,BufLen);l.emit(Load,handle);l.emit(Field,1);l.emit('<',U64);
     int full=l.emit(Zero);
     l.emit(Push);l.emit(Load,handle);l.emit(Load,first);l.emit(BufOp,BufPush);
     int end=l.emit(Jump);l.patch(full);l.emit(Push,0,1);l.emit(Load,first);l.patch(end);
     l.emit(Pack,2);l.live=old;return true;
   }
   for(int j=n-2;j>=0;j--)l.emit(Load,first+j);
   l.live=old;
 }
 l.emit(BufOp,op);
 int ty=filled?t.subst(elem,bound):0;
 if(filled&&(param(ty)||l.record(ty)||t.kind(ty)==bufferKind)){ // the first item is x itself, and each other one a copy of it
   int old=l.live;
   // The library repeats a T without a copier only where a trait of its own limits T to numbers.
   int all=l.bind(-1,U64),none=-1;l.emit(Store,all);
   if(param(ty)){
     if(l.held(copierType(t,ty)))none=l.emit(Zero); // plain values are done
     else{if(!l.keeps())l.fail(5,token);l.emit(Load,all);return true;}}
   else if(!l.separable(ty)){l.fail(5,token);return true;}
   int id=l.bind(-1,U64);l.emit(Push,0,1);l.emit(Store,id);
   int start=l.emit(Load,all);l.emit(BufOp,BufLen);l.emit(Load,id);l.emit('>',U64);
   int end=l.emit(Zero);
   l.emit(Load,all);l.emit(Load,id);
   l.emit(Load,all);l.emit(Load,id);l.emit(BufOp,BufGet);l.separate(ty,token);
   l.emit(BufOp,BufSet);l.emit(Drop);
   l.emit(Load,id);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,id);
   l.emit(Jump,start);l.patch(end);if(none>=0)l.patch(none);
   l.emit(Load,all);l.live=old;
 }
 return true;
}
