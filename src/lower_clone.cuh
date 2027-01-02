#pragma once
// `.clone()` on a built-in or plain user type. A type with a clone function of its own never gets here.
// True when a copy of the records in ty shares nothing writable with the original. A buf, slice,
// function or type parameter somewhere inside means no, and so does a type with too many parts.
D __noinline__ bool clonable(Lower&l,int ty){
 int seen[32],n=0;seen[n++]=ty;
 for(int j=0;j<n;j++){
 int q=l.under(seen[j]),k=l.types.kind(q),args[MaxFields]={};
 if(integer(q)||floating(q)||q==Bool||q==Unit||q==Str||k==SimdOf)continue;
 int parts=0,list=0,decl=-1;
 if(k==ArrayOf||k==OptionOf)parts=1;
 else if(k==ResultOf)parts=2;
 else if(k==TupleOf){list=l.types.a(q);for(int z=list;z>0;z=l.types.b(z))parts++;}
 else{
 if(k&&k!=Instance)return false;
 decl=l.nominal(q,args);if(decl<0||(l.d[decl].tag!=Struct&&l.d[decl].tag!=Enum)||(l.d[decl].flags&Linear))return false;
 parts=l.d[decl].tag==Struct?l.d[decl].count:l.d[decl].arity;}
 for(int p=0;p<parts;p++){
 int part;
 if(decl>=0)part=l.types.subst(l.d[decl].tag==Struct?l.d[decl].types[p]:l.d[decl].params[p],args);
 else if(list){part=l.types.a(list);list=l.types.b(list);}
 else part=p?l.types.b(q):l.types.a(q);
 int z=0;while(z<n&&seen[z]!=part)z++;
 if(z<n)continue;
 if(n==32)return false;
 seen[n++]=part;}}
 return true;}
enum CloneWalk{Classify,AnyBuf,MarkParts};
constexpr int CloneParts=256; // structs, enums, tuples and results one type may hold, at any depth
D bool requestCloneFn(Lower&l,int decl);
// Goes through the types inside ty once each. Scalars, options, arrays, bufs and vectors take no place.
// Classify: 0 = not clonable, 1 = plain (no buf), 2 = deep (contains buf/Vec).
// AnyBuf: the same for a type known to be clonable, so the first buf ends it.
// MarkParts: requests a clone function for every non-generic struct and enum in clonable ty that holds a buf.
template<CloneWalk Walk> D __noinline__ int cloneWalk(Lower&l,int ty){
 int seen[CloneParts],n=0;bool hasBuf=false;
 auto add=[&](int part){
 for(;;){
 part=l.under(part);int k=l.types.kind(part);
 if(k==BufOf)hasBuf=true;
 else if(int elem=vecElement(l,part)){hasBuf=true;part=elem;continue;}
 else if(k!=ArrayOf&&k!=OptionOf)break;
 part=l.types.a(part);}
 if(integer(part)||floating(part)||part==Bool||part==Unit||part==Str||l.types.kind(part)==SimdOf)return true;
 // Only the emitter sees the final marks. A requested non-generic record
 // or enum has already passed classification and contains a buffer.
 if constexpr(Walk==Classify)if(l.emittingClone&&unsigned(part-Named)<unsigned(l.r->nf)&&
    (l.d[part-Named].flags&(HasCloneFn|NeedClone))){hasBuf=true;return true;}
 for(int z=0;z<n;z++)if(seen[z]==part)return true;
 if(n==CloneParts)return false;
 seen[n++]=part;return true;};
 if(!add(ty))return 0;
 for(int j=0;j<n&&!(Walk==AnyBuf&&hasBuf);j++){
 int q=seen[j],k=l.types.kind(q),args[MaxFields]={};
 if(k==ResultOf){if(!add(l.types.a(q))||!add(l.types.b(q)))return 0;continue;}
 if(k==TupleOf){for(int z=l.types.a(q);z>0;z=l.types.b(z))if(!add(l.types.a(z)))return 0;continue;}
 if(k&&k!=Instance)return 0;
 int decl=l.nominal(q,args);
 if(decl<0||(l.d[decl].tag!=Struct&&l.d[decl].tag!=Enum)||(l.d[decl].flags&Linear))return 0;
 Decl&d=l.d[decl];
 if constexpr(Walk==MarkParts)if(q!=ty&&!d.generics&&cloneWalk<AnyBuf>(l,q)>=2)requestCloneFn(l,decl);
 int parts=d.tag==Struct?d.count:d.arity;
 for(int p=0;p<parts;p++)if(!add(l.types.subst(d.tag==Struct?d.types[p]:d.params[p],args)))return 0;}
 return hasBuf?2:1;}
D int clonableKind(Lower&l,int ty){return cloneWalk<Classify>(l,ty);}
// Marks a non-generic Struct/Enum to receive a generated clone function in its g.f[decl] slot.
D bool requestCloneFn(Lower&l,int decl){
 if(l.d[decl].flags&(HasCloneFn|NeedClone))return true;
 if(decl<l.base)return false;
 int old=atomicOr(&l.d[decl].flags,NeedClone);
 if(!(old&NeedClone)){Report*dst=l.r->shared?l.r->shared:l.r;atomicAdd(&dst->needClone,1);}
 return true;}
// Marks all non-generic Struct/Enum descendants containing buf/Vec so emitClones can run in one pass.
D void markCloneClosure(Lower&l,int rootDecl){cloneWalk<MarkParts>(l,Named+rootDecl);}
// Deep-clones a value containing buf<T>/Vec<T> on top of the operand stack.
D __noinline__ void cloneDeep(Lower&l,int ty,int x,int depth){
 if(l.r->error)return;
 if(depth>12||stackLow(l.top)){l.fail(8,x);return;}
 int q=l.under(ty),k=l.types.kind(q);
 int ck=clonableKind(l,q);
 if(ck<=1){if(ck==1)l.owned(q,1);return;}
 if(depth>0&&(!k||k==Instance)){
 int decl=l.nominal(q);
 if(decl>=0&&!l.d[decl].generics&&(l.d[decl].tag==Struct||l.d[decl].tag==Enum)){
 if(l.self->tag==Struct||l.self->tag==Enum){
 if(!(l.d[decl].flags&(HasCloneFn|NeedClone))){l.fail(8,x);return;}
 }else if(!requestCloneFn(l,decl)){l.fail(5,x);return;}
 l.emit(Invoke,decl,1);return;}}
 if(k==BufOf){
 l.emit(BufOp,BufClone);
 int elem=l.types.a(q);
 if(clonableKind(l,elem)>=2||l.record(elem)){
 int old=l.live,id=l.bind(-1,U64);
 l.emit(Push);l.emit(Store,id);
 int start=l.emit(Dup);l.emit(BufOp,BufLen);l.emit(Load,id);l.emit('>',U64);
 int end=l.emit(Zero);
 l.emit(Dup);l.emit(Load,id);l.emit(ViewAddr);
 l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,elem,x,depth+1);
 l.emit(StoreInd);
 l.emit(Load,id);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,id);
 l.emit(Jump,start);l.patch(end);l.live=old;}
 return;}
 if(k==ArrayOf){
 l.emit(Copy);
 int elem=l.types.a(q),len=l.types.b(q),old=l.live,id=l.bind(-1,U64);
 l.emit(Push);l.emit(Store,id);
 int start=l.emit(Load,id);l.emit(Push,0,len);l.emit('<',U64);
 int end=l.emit(Zero);
 l.emit(Dup);l.emit(Load,id);l.emit(IndexAddr);
 l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,elem,x,depth+1);
 l.emit(StoreInd);
 l.emit(Load,id);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,id);
 l.emit(Jump,start);l.patch(end);l.live=old;return;}
 if(k==OptionOf){
 int elem=l.types.a(q);
 l.emit(Dup);l.emit(Field,0);int skip=l.emit(Zero);
 l.emit(Copy);l.emit(Dup);l.emit(FieldAddr,1);l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,elem,x,depth+1);
 l.emit(StoreInd);l.patch(skip);return;}
 if(k==ResultOf){
 l.emit(Copy);
 for(int side=0;side<2;side++){
 int pt=side?l.types.b(q):l.types.a(q);
 if(clonableKind(l,pt)<2&&!l.whole(pt))continue;
 l.emit(Dup);l.emit(Field,0);l.emit(Push,0,side);l.emit(Eq,U64);int miss=l.emit(Zero);
 l.emit(Dup);l.emit(FieldAddr,1);l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,pt,x,depth+1);
 l.emit(StoreInd);l.patch(miss);}
 return;}
 if(k==TupleOf){
 l.emit(Copy);int j=0;
 for(int z=l.types.a(q);z>0;z=l.types.b(z),j++){
 int pt=l.types.a(z);
 if(clonableKind(l,pt)<2&&!l.whole(pt))continue;
 l.emit(Dup);l.emit(FieldAddr,j);l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,pt,x,depth+1);
 l.emit(StoreInd);}
 return;}
 int args[MaxFields]={},decl=l.nominal(q,args);
 if(decl<0)return;
 Decl&d=l.d[decl];
 if(d.tag==Struct){
 l.emit(Copy);
 for(int j=0;j<d.count;j++){
 int pt=l.types.subst(d.types[j],args);
 if(clonableKind(l,pt)<2&&!l.whole(pt))continue;
 l.emit(Dup);l.emit(FieldAddr,j);l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,pt,x,depth+1);
 l.emit(StoreInd);}
 return;}
 if(d.tag==Enum&&d.arity){
 l.emit(Copy);
 for(int v=0;v<d.count;v++){
 int w=d.width(v);bool need=false;
 for(int p=0;p<w;p++){
 int pt=l.types.subst(d.params[d.types[v]+p],args);
 if(clonableKind(l,pt)>=2||l.whole(pt)){need=true;break;}}
 if(!need)continue;
 l.emit(Dup);l.emit(Field,0);l.emit(Push,0,v);l.emit(Eq,U64);int miss=l.emit(Zero);
 for(int p=0;p<w;p++){
 int pt=l.types.subst(d.params[d.types[v]+p],args);
 if(clonableKind(l,pt)<2&&!l.whole(pt))continue;
 l.emit(Dup);l.emit(FieldAddr,p+1);l.emit(Dup);l.emit(LoadInd);
 cloneDeep(l,pt,x,depth+1);
 l.emit(StoreInd);}
 l.patch(miss);}}
}
// Emit one loop for each nested vector, and one for the leaf if it
// contains writable records. Each loop leaves the destination address on
// the operand stack until the inner copy is complete. own: a clone function of an item's type counts.
D __noinline__ bool cloneVec(Lower&l,int elem,int x,bool raw=false,bool own=true){
 int depth=0,leaf=elem;
 while(int inner=vecElement(l,leaf)){
   if(++depth>=32||(own&&l.method(l.nominal(leaf),x)>=0))return false;
   leaf=inner;
 }
 // Type parameters are opaque words. Clone each through its bound
 // dictionary so record-backed values do not share writable fields.
 bool generic=param(leaf);
 if(!generic&&!clonable(l,leaf))return false;
 struct Loop {int id,start,end;};
 Loop loops[32];
 int old=l.live,n=0;
 for(;;){
   if(n||!raw)l.emit(Field,0);
   l.emit(BufOp,BufClone);
   if(n==depth&&!generic&&!l.record(leaf)){if(n||!raw)l.emit(Pack,1);break;}
   int id=l.bind(-1,U64);
   l.emit(Push);l.emit(Store,id);
   int start=l.emit(Dup);l.emit(BufOp,BufLen);l.emit(Load,id);l.emit('>',U64);
   int end=l.emit(Zero);
   l.emit(Dup);l.emit(Load,id);l.emit(ViewAddr);
   l.emit(Dup);l.emit(LoadInd);
   if(l.r->error){l.live=old;return true;}
   loops[n++]={id,start,end};
   if(n>depth){if(generic)l.apply(CloneTrait,0,leaf,1,x);else l.duplicate(leaf);break;}
 }
 while(n&&!l.r->error){
   Loop q=loops[--n];
   l.emit(StoreInd);
   l.emit(Load,q.id);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,q.id);
   l.emit(Jump,q.start);l.patch(q.end);
   if(n||!raw)l.emit(Pack,1);
 }
 l.live=old;return true;
}
// value of type ty -> a value that shares nothing writable with it, also for owners without Clone.
D __noinline__ void Lower::separate(int ty,int x){
 if(param(ty)){copyOpen(ty);return;}
 int raw=types.kind(ty)==BufOf,elem=raw?types.a(ty):vecElement(*this,ty);
 if(elem){if(!cloneVec(*this,elem,x,raw,false))fail(5,x);}
 else if(record(ty)){if(!clonable(*this,ty)&&clonableKind(*this,ty)>=2)cloneDeep(*this,ty,x,0);else duplicate(ty);}}
// A field or item of type ty was read. kept: from a constant, which keeps its value, so a new owner (own)
// gets lists of its own, also inside an Option or enum, where separate() leaves them shared.
D __noinline__ void Lower::partCopy(int ty,int x){
 if(clonableKind(*this,ty)<2)owned(ty,1);
 else{if(record(ty))separate(ty,x);else cloneDeep(*this,ty,x,0);lent=~h->no;}}
D void Lower::part(bool kept,int ty,int x,int own){
 if(!kept)owned(ty,own);
 else if(own)partCopy(ty,x);
 else lent=h->no;}
// Whether separate() can keep its word for ty. A type that is Copy needs no question.
D __noinline__ bool Lower::separable(int ty){
 return param(ty)||!record(ty)||vecElement(*this,ty)||clonable(*this,ty)||clonableKind(*this,ty)>=2;}
// The receiver is on the stack. Strings and enum payloads are never written in place, so they stay shared.
D __noinline__ bool cloned(Lower&l,int ty,int x){
 int decl=l.nominal(ty);
 if(decl>=0&&l.dotMethod(decl,x)>=0)return false;
 if(l.types.kind(ty)==BufOf&&cloneVec(l,l.types.a(ty),x,true))return true;
 if(int elem=vecElement(l,ty);elem&&cloneVec(l,elem,x))return true;
 if(clonable(l,ty)){l.owned(ty,1);return true;} // holds no vector, at any depth
 int kind=clonableKind(l,ty);if(kind<2){if(kind)l.owned(ty,1);return kind;} // plain, but of many types
 if(decl>=0&&!l.d[decl].generics&&(l.d[decl].tag==Struct||l.d[decl].tag==Enum)){
 if(!requestCloneFn(l,decl))return false;
 l.emit(Invoke,decl,1);return true;}
 cloneDeep(l,ty,x,0);return !l.r->error;}

// True for a linear type, also as a part of a struct, enum, tuple, Result, Option or array. The linear() of the
// ownership pass knows each of these, so it checks every value that this lets pass.
D __noinline__ bool linearPart(Lower&l,int ty){
 int todo[16],n=0;todo[n++]=ty;
 while(n){
 int q=todo[--n],k=l.types.kind(q);
 if(l.linear(q))return true;
 if(int decl=l.nominal(q);decl>=0&&l.d[decl].facts&HasLinear)return true; // in a field or a payload
 if(k==TupleOf){for(int z=l.types.a(q);z>0;z=l.types.b(z)){if(n==16)return false;todo[n++]=l.types.a(z);}}
 else if(k==ResultOf){if(n>14)return false;todo[n++]=l.types.a(q);todo[n++]=l.types.b(q);}
 else if(k==OptionOf||k==ArrayOf)todo[n++]=l.types.a(q);}
 return false;}

// Only the taken arm executes this code. Never call a user-defined
// clone method for an implicit copy.
D __noinline__ void Lower::cloneArm(int ty,int x){
 if(r->error)return;
 int ck=clonableKind(*this,ty);
 // An Option, Result or enum is copied for the list inside it. One that holds no list is never written in place.
 if(!record(ty)&&(ck<2||types.kind(ty)==BufOf))return;
 if(ck==1)return;
 int decl=nominal(ty);
 // A linear arm moves its value: the ownership pass checks that every path consumes it exactly once,
 // including paths that leave early. A Copy type with a view in it holds no buffer of its own.
 if(!ck){if(linearPart(*this,ty))h->owns=1;else if(decl<0||!(d[decl].flags&Copied))fail(5,x);return;}
 if(decl>=0&&!d[decl].generics&&(d[decl].tag==Struct||d[decl].tag==Enum)){
 if(!requestCloneFn(*this,decl)){fail(5,x);return;}
 emit(Invoke,decl,1);return;}
 cloneDeep(*this,ty,x,0);}
