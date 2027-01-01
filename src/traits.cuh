#pragma once
// Traits and impls. A trait is laid out like a service: its operations follow it as Sig items,
// where Self is the type parameter SelfType. An impl is laid out like a layer: home is its trait,
// types[0] its target, types[1] its trait arguments, and its operations follow as Fn items that share its type parameters.
constexpr int SelfType=Param+MaxFields-1;
// A bound `T: Tr` as a type, which also names the hidden local that holds its dictionary.
// Self comes first, followed by the arguments of Tr in declaration order.
D int boundType(Types&types,int trait,int ty,int params=0){
 int list=types.make(Cons,ty,params);return list?types.make(Instance,Named+trait,list):0;}
// What a bound `T: Copy` passes, and any type parameter of a function such as Vec.filled: 0 when copying the word is enough, or else a record whose first
// word is a function that copies a T. An unknown T cannot tell a number from a record.
D int copierType(Types&types,int ty){return boundType(types,CloneTrait,ty,Unit);}
// Impls are found by trait and target, their operations by target and name. Only the outer
// constructor of the target counts: one trait has one impl for all Vec<T>, and one for all tuples of two.
D int outer(Types&types,int ty){
 int k=types.kind(ty);if(k==Instance)return types.a(ty);if(!k)return ty;
 int n=0;if(k==TupleOf)for(int q=types.a(ty);q;q=types.b(q))n+=16;
 return -k-n;}
D unsigned implHash(int base,unsigned what){
 unsigned h=(unsigned(base)*2654435761u^what)*2246822519u;return h^(h>>15);}
D void implant(Job&g,unsigned h,int i){
 for(;;h++)if(atomicCAS(g.names.slot+(h&g.names.mask),-1,i)<0)return;}
// The first impl in source order, so a repeated one cannot depend on scheduling.
D __noinline__ int implOf(Job&g,int trait,int ty){
 int base=outer(g.types,ty),best=-1;
 for(int level=0;level<g.names.levels();level++)for(unsigned p=implHash(base,trait);;p++){
 int j=g.names.at(level,p);if(j<0)break;
 if(g.d[j].tag==Impl&&g.d[j].home==trait&&outer(g.types,g.d[j].types[0])==base&&(best<0||j<best))best=j;}
 return best;}
constexpr int DefaultOf=-(1<<30); // in place of the target of an impl, whose outer types end far above
// The trait operation that name means on a value of type ty, as its Sig: one that an impl for ty
// defines, or one with a default body of a trait that has an impl for ty. -1 without one, and -2 if
// several traits offer the name.
D __noinline__ int implOperation(Job&g,int ty,int name){
 int base=outer(g.types,ty),found=-1;unsigned text=Names::hash(g,name);
 for(int target:{base,DefaultOf})for(int level=0;level<g.names.levels();level++)for(unsigned p=implHash(target,text);;p++){
 int j=g.names.at(level,p);if(j<0)break;
 Decl&v=g.d[j];int o=v.owner,sig;
 if(o<0||v.tag!=(target==DefaultOf?Sig:Fn)||!g.same(v.name,name))continue;
 if(v.tag==Sig){if(!v.standard()||implOf(g,o,ty)<0)continue;sig=j;}
 else{if(g.d[o].tag!=Impl||outer(g.types,g.d[o].types[0])!=base)continue;sig=operation(g,g.d[o].home,name);}
 if(sig<0||sig==found)continue;
 if(found>=0)return -2;
 found=sig;}
 return found;}
// The trait a path names, -1 for a marker with no operations, -2 for an unknown name.
D int traitAt(Cursor&c){
 int first=c.p,x=0,j=c.path(x);
 // A type meets a marker by its parts, never by an impl. std declares them as @prelude traits.
 bool marker=c.eq(x,"Copy")||c.eq(x,"Discard")||c.eq(x,"Storable")||c.eq(x,"Portable")||c.eq(x,"Shareable");
 if(j>=0)return c.d[j].tag!=Trait?-2:marker&&c.d[j].flags&Everywhere?-1:j;
 // Only the prelude and std can supply a built-in when lookup failed.
 if(x!=first&&!(x==first+2&&c.eq(first,W("std"))))return -2;
 return c.eq(x,"Eq")?EqTrait:c.eq(x,"Ord")?OrdTrait:c.eq(x,"Clone")?CloneTrait:marker?-1:-2;}
D __noinline__ int traitArgs(Cursor&c,int trait){
 int count=c.d[trait].generics,list=0;
 if(c.take('<'))list=c.types_('>',false);
 for(int q=list;q;q=c.types.b(q))count--;
 if(count||c.d[trait].generics>=MaxFields)c.fail(4,c.p);
 return list;}
// The copiers a declaration is passed, behind its other bounds.
D __noinline__ void copiers(Cursor&c,Decl&d){
 if(d.intrinsic||(d.tag!=Fn&&d.tag!=Impl))return;
 unsigned left=d.copied;
 // filled repeats a value of any type, and every item has to be one of its own.
 if(d.tag==Fn&&d.member&&c.eq(d.member,"filled"))left=(1u<<d.generics)-1;
 for(;left;left&=left-1){
 int key=copierType(c.types,Param+__ffs(left)-1);
 if(!key||d.bounds==MaxNeeds){c.fail(8,d.name);return;}
 d.bound[d.bounds++]=key;}}
// Collects the bounds of a type parameter list. p is left where it was.
D __noinline__ void bounds(Cursor&c,Decl&d){
 int back=c.p,n=0;
 for(int q=d.generic;q&&!c.r->error;q=c.nextGeneric(q),n++){
 if(c.k(q+1)!=':')continue;
 c.p=q+2;
 do{
 bool lifted=c.take('?');int x=c.p,j=traitAt(c);
 if(!lifted&&j==-1&&c.eq(c.p-1,"Copy"))d.copied|=1u<<n; // the last name of the path
 if(lifted||j==-1)continue;
 if(j<0){c.fail(10,x);return;}
 if(d.bounds==MaxNeeds){c.fail(8,x);return;}
 int args=traitArgs(c,j);
 int key=boundType(c.types,j,Param+n,args);
 if(!key){c.fail(8,x);return;}
 d.bound[d.bounds++]=key;
 }while(c.take('+')&&!c.r->error);}
 c.p=back;
 if(!c.r->error)copiers(c,d);}
// Reads `<T> Trait for Type` after impl. Every operation reads it again for its Self.
D __noinline__ int implHead(Cursor&c,int&trait,int&args){
 if(c.at('<'))c.generics();
 int x=c.p;trait=traitAt(c);
 if(trait<0){c.fail(trait==-1?5:10,x);return 0;}
 args=traitArgs(c,trait);
 if(!c.eat(W("for"))){c.fail(3,c.p);return 0;}
 return c.type();}
// Takes back the derives of d that do not mean a trait of std. modifiers() reads them before names can be
// looked up, so there the last word alone sets the flag: @derive(other.Hash) sets DeriveHash. Blood lets a type
// derive a trait without a deriver while nothing uses it, but refuses a path that leads nowhere.
D __noinline__ void ownDerives(Job&g,Decl&d){
 int at=d.name;while(g.k(at-1)=='.')at-=2;
 at--;while(g.eq(at-1,W("pub"))||g.eq(at-1,W("priv"))||g.eq(at-1,W("linear")))at--;
 for(int p=attributesFrom(g,at);p<at;p++){
 if(g.k(p)!='@'||!g.eq(p+1,W("derive")))continue;
 for(int q=p+3,end=g.t[p+2].mate;q<end;q++){
 if(g.k(q)!='a')continue;
 int first=q,last=0;Path path,above;
 while(g.k(q+1)=='.'&&g.k(q+2)=='a'){above=path;last=q;path.add(g,q);q+=2;}
 int flag=derived(g,q);
 // Without std loaded, std.Hash and a bare Hash name nothing. A bare Copy is that of std even beside another.
 if(flag&&(last?g.eq(first,W("std")):flag==Copied))continue;
 int j=last&&g.upper(last)?above.find(g,last,q):path.find(g,q);
 // Without std loaded, one of its names cannot be looked up. Default is the only other one that is found bare.
 if(j<0){if(last?flag||g.names.library()||!g.eq(first,W("std")):!flag&&!g.eq(q,"Default"))g.fail(10,first);}
 else if(g.d[j].tag!=Trait||g.d[j].space!=StdSpace)d.flags&=~flag;}}}
// Parses an impl, or prepares Self for an operation of a trait or impl.
D void implement(Cursor&c,Decl&d,int i){
 if(d.tag==Impl){
 c.p=d.begin;int ty=implHead(c,d.home,d.types[1]);d.types[0]=c.self=ty;if(c.r->error)return;
 if(c.p!=d.body){c.fail(3,c.p);return;}
 bounds(c,d);implant(c,implHash(outer(c.types,ty),d.home),i);return;}
 if(d.owner<0)return;
 Decl&o=c.d[d.owner];
 if(o.tag==Trait){c.self=SelfType;d.generic=o.generic;d.generics=o.generics;
 if(d.standard())implant(c,implHash(DefaultOf,Names::hash(c,d.name)),i);}
 if(o.tag!=Impl)return;
 int back=c.p,trait,args;c.p=o.begin;c.self=implHead(c,trait,args);c.p=back;
 if(!c.r->error)implant(c,implHash(outer(c.types,c.self),Names::hash(c,d.name)),i);}
// An impl defines every operation of its trait that has no default body, with the trait's signature for its target.
D void conform(Job&g,Decl&d,int i){
 Decl&o=g.d[d.tag==Impl?i:d.owner];
 if(d.tag==Impl){
 Decl&t=g.d[d.home];
 int of=outer(g.types,d.types[0]),derived=d.home==EqTrait?DeriveEq:d.home==OrdTrait?DeriveOrd:t.space!=StdSpace?0:g.eq(t.name,"Show")?DeriveShow:g.eq(t.name,"Hash")?DeriveHash:g.eq(t.name,"BitFlags")?DeriveBits:0;
 if(implOf(g,d.home,d.types[0])!=i||(of>=Named&&of<Composite&&g.d[of-Named].flags&derived))g.fail(7,d.name);
 for(int j=1;j<=t.ops;j++)if(!g.d[d.home+j].standard()&&operation(g,i,g.d[d.home+j].name)<0)g.fail(4,d.name);
 return;}
 d.home=o.home;int s=operation(g,o.home,d.name);
 if(s<0){g.fail(10,d.name);return;}
 Decl&v=g.d[s];int args[MaxFields]={};args[MaxFields-1]=o.types[0];
 if(g.d[o.home].generics){
 int k=0;
 for(int q=o.types[1];q;q=g.types.b(q)){
 if(k==MaxFields-1){g.fail(8,d.name);return;}
 args[k++]=g.types.a(q);}}
 d.slot=v.slot;d.fallible=v.fallible;
 bool ok=g.types.subst(v.ret,args)==d.ret&&v.count==d.count&&v.needs==d.needs&&v.fails==d.fails&&v.muts==d.muts;
 for(int a=0;ok&&a<v.count;a++)ok=g.types.subst(v.types[a],args)==d.types[a];
 for(int a=0;ok&&a<v.needs;a++)ok=d.need[a]==v.need[a];
 if(!ok)g.fail(4,d.name);}
