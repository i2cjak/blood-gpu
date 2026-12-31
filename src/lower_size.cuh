#pragma once
// Blood source layout is independent of the backend's word-strided storage.
// Pack the byte size above the low byte containing the alignment.
enum {LayoutBoth,LayoutSize,LayoutAlign};
D __noinline__ void emitLayout(Lower&l,int ty,int x,int mode){
 if(param(ty)){
 unsigned bit=1u<<(ty-Param),mask=l.self->layouts;
 if(!(mask&bit)){l.fail(5,x);return;}
 int slot=l.self->count+l.self->bounds+l.self->needs+__popc(mask&(bit-1));
 l.emit(Load,l.reach(slot));
 if(mode==LayoutSize){l.emit(Push,0,8);l.emit(Num::Shr,U64);}
 if(mode==LayoutAlign){l.emit(Push,0,255);l.emit('&',U64);}
 return;}
 auto&t=l.types;
 U count=1;
 while(t.kind(ty)==ArrayOf){
 unsigned n=t.b(ty);
 if(n&&count>((~0ull>>8)/n)){l.fail(5,x);return;}
 count*=n;ty=t.a(ty);}
 if(t.kind(ty)==Instance){
 int id=l.nominal(ty);
 if(id>=0&&l.d[id].space==StdSyncSpace&&l.eq(l.d[id].name,"Atomic")){
 ty=t.a(t.b(ty));if(ty!=Bool&&!number(ty)){l.fail(5,x);return;}}}
 U size,alignment;
 if(ty==Unit){size=0;alignment=1;}
 else if(ty==Bool)size=alignment=1;
 else if(number(ty))size=alignment=widthOf(ty);
 else if(ty==Str){size=24;alignment=8;}
 else if(t.kind(ty)==SliceOf){size=16;alignment=8;}
 else {
 int align=1,bytes=l.sizeC(ty,align);
 if(bytes<0){if(!l.r->error)l.fail(5,x);return;}
 size=bytes;alignment=align;}
 if(size&&(count>((~0ull>>8)/size)||size*count>0x7fffffffULL)){l.fail(5,x);return;}
 size*=count;
 l.emit(Push,0,mode==LayoutSize?size:mode==LayoutAlign?alignment:(size<<8)|alignment);}
D __noinline__ int layoutArguments(Lower&l,unsigned mask,const int*bound,int x){
 for(unsigned bits=mask;bits&&!l.r->error;bits&=bits-1)
 emitLayout(l,bound[__ffs(bits)-1],x,LayoutBoth);
 return __popc(mask);}
