#pragma once
// `.clone()` on a built-in or plain user type. A type with a clone function of its own never gets here.
// True when a copy of the records in ty shares nothing writable with the original. A buf, slice,
// function or type parameter somewhere inside means no, and so does a type with too many parts.
D __noinline__ bool clonable(Lower&l,int ty){
 int seen[32],n=0;seen[n++]=ty;
 for(int j=0;j<n;j++){
 int q=l.under(seen[j]),k=l.types.kind(q),args[MaxFields]={};
 if(integer(q)||floating(q)||q==Bool||q==Unit||q==Str)continue;
 int parts=0,list=0,decl=-1;
 if(k==ArrayOf||k==OptionOf)parts=1;
 else if(k==ResultOf)parts=2;
 else if(k==TupleOf){list=l.types.a(q);for(int z=list;z>0;z=l.types.b(z))parts++;}
 else{
 if(k&&k!=Instance)return false;
 decl=l.nominal(q,args);if(decl<0||(l.d[decl].tag!=Struct&&l.d[decl].tag!=Enum))return false;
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
// Emit one loop for each nested vector, and one for the leaf if it
// contains writable records. Each loop leaves the destination address on
// the operand stack until the inner copy is complete.
D __noinline__ bool cloneVec(Lower&l,int elem,int x){
 int depth=0,leaf=elem;
 while(int inner=vecElement(l,leaf)){
   if(++depth>=32||l.method(l.nominal(leaf),x)>=0)return false;
   leaf=inner;
 }
 if(!clonable(l,leaf))return false;
 struct Loop {int id,start,end;};
 Loop loops[32];
 int old=l.live,n=0;
 for(;;){
   l.emit(Field,0);l.emit(BufOp,BufClone);
   if(n==depth&&!l.record(leaf)){l.emit(Pack,1);break;}
   int id=l.bind(-1,U64);
   l.emit(Push);l.emit(Store,id);
   int start=l.emit(Dup);l.emit(BufOp,BufLen);l.emit(Load,id);l.emit('>',U64);
   int end=l.emit(Zero);
   l.emit(Dup);l.emit(Load,id);l.emit(ViewAddr);
   l.emit(Dup);l.emit(LoadInd);
   if(l.r->error){l.live=old;return true;}
   loops[n++]={id,start,end};
   if(n>depth){l.duplicate(leaf);break;}
 }
 while(n&&!l.r->error){
   Loop q=loops[--n];
   l.emit(StoreInd);
   l.emit(Load,q.id);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,q.id);
   l.emit(Jump,q.start);l.patch(q.end);
   l.emit(Pack,1);
 }
 l.live=old;return true;
}
// The receiver is on the stack. Strings and enum payloads are never written in place, so they stay shared.
D __noinline__ bool cloned(Lower&l,int ty,int x){
 int decl=l.nominal(ty);
 if(decl>=0&&l.method(decl,x)>=0)return false;
 if(int elem=vecElement(l,ty))return cloneVec(l,elem,x);
 if(!clonable(l,ty))return false;
 l.owned(ty,1);return true;}
