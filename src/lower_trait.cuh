#pragma once
// A dictionary is a record [code of each operation in trait order, state], like a service
// provider. The state holds the dictionaries an impl's own bounds need. An operation gets its
// dictionary as the last argument.
// The type parameters of a trait, as the arguments its own default bodies see.
D int Lower::ownParams(Decl&o){int list=0;for(int j=o.generics-1;j>=0;j--)list=types.make(Cons,Param+j,list);return list;}
// Loads the dictionary of a bound in scope.
D bool Lower::held(int key){
 for(int j=live-1;j>=0;j--){Local&v=h->locals[scope[j]];if(v.name==-1&&v.ty==key){emit(Load,reach(j));return true;}}
 if(self->owner<0)return false;
 Decl&o=d[self->owner];
 if(o.tag==Trait&&key==boundType(types,self->owner,SelfType,ownParams(o))){emit(Load,reach(self->inputs()-1));return true;}
 if(o.tag!=Impl)return false;
 for(int j=0;j<o.bounds;j++)if(o.bound[j]==key){
 emit(Load,reach(self->inputs()-1));emit(Field,d[self->home].ops);emit(Field,j);return true;}
 return false;}
// The operation of an impl for the trait operation sig, or the default body. An impl of the library may
// lack both: the impl has the error then, and its users fail too.
D int Lower::supplied(int impl,int sig,int x){
 int j=::operation(*this,impl,d[sig].name);if(j>=0)return j;if(!d[sig].standard())fail(4,x);return sig;}
// std.Ord.unordered is true if any field of the active variant is
// unordered. Never read the payload of another variant.
D __noinline__ void unorderedValue(Lower&l,int ty,int x,int level){
 if(l.r->error)return;
 if(level>32||stackLow(l.top)){l.fail(8,x);return;}
 int args[MaxFields]={},decl=l.nominal(ty,args);
 if(param(ty)||(decl>=0&&implOf(l,OrdTrait,ty)>=0)){l.apply(OrdTrait,1,ty,1,x,level);return;}
 if(floating(ty)){l.emit(Dup);l.emit(Ne,ty);return;}
 if(integer(ty)||ty==Unit||ty==Bool||ty==Str){l.emit(Drop);l.emit(Push);return;}
 int old=l.live,id=l.bind(-1,ty),done=-1;
 l.emit(Store,id);
 auto part=[&](int slot,int of){
   l.emit(Load,id);l.emit(Field,slot);
   unorderedValue(l,l.types.subst(of,args),x,level+1);
   l.emit(Not);done=l.emit(Zero,done);
 };
 if(l.types.kind(ty)==TupleOf){
   int n=0;for(int q=l.types.a(ty);q&&!l.r->error;q=l.types.b(q))part(n++,l.types.a(q));
 }else if(decl<0||(decl!=OptionItem&&decl!=ResultItem&&!(l.d[decl].flags&DeriveOrd)))l.fail(4,x);
 else{
   Decl&e=l.d[decl];
   if(e.tag==Struct){for(int j=0;j<e.count;j++)part(j,e.types[j]);}
   else for(int v=0;v<e.count&&e.arity&&!l.r->error;v++){
     if(!e.width(v))continue;
     l.emit(Load,id);l.emit(Field,0);l.emit(Push,0,v);l.emit(Eq,U64);int next=l.emit(Zero);
     for(int j=0;j<e.width(v);j++)part(j+1,e.params[e.types[v]+j]);
     l.patch(next);
   }
 }
 l.emit(Push);
 if(done>=0){int end=l.emit(Jump);l.patchChain(done);l.emit(Push,0,1);l.patch(end);}
 l.live=old;}
// Pushes what a Copy bound passes for ty, see copierType.
D __noinline__ void Lower::copier(int ty,int x){
 if(param(ty)){fail(4,x);return;}
 if(!record(ty)&&types.kind(ty)!=BufOf){emit(Push);return;}
 // The copy of a Box<T> needs the copier of T, which lies in this frame.
 int skip=emit(Jump),entry=h->no,old=live;
 Thunk here{0,live,ty,false,false,thunk};thunk=&here;
 here.save=bind(-1,U64);int first=bind(-1,ty);
 int enter=emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32);
 emit(Load,first);separate(ty,x);
 if(!here.captured)h->ir[enter].val|=OwnFrame;
 leave();thunk=here.outer;live=old;patch(skip);
 emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);}
// Pushes the dictionary of a trait for a type.
D __noinline__ void Lower::dictionary(int trait,int ty,int x,int level,int params){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(held(boundType(types,trait,ty,params)))return;
 if(params==Unit){copier(ty,x);return;}
 if(param(ty)){
  if(trait==CloneTrait&&whole(ty)&&held(copierType(types,ty))){
   emit(Dup);int plain=emit(Zero),end=emit(Jump);
   patch(plain);emit(Drop);
   int skip=emit(Jump),entry=h->no,old=live;
   Thunk here{0,live,ty,false,false,thunk};thunk=&here;
   here.save=bind(-1,U64);int first=bind(-1,ty);
   emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32|OwnFrame);
   emit(Load,first);leave();thunk=here.outer;live=old;patch(skip);
   emit(CodeAddr,entry);emit(Pack,1);patch(end);return;}
  unsigned cp=self->copied|(self->owner>=0&&d[self->owner].tag==Impl?d[self->owner].copied:0u);
  if(trait==CloneTrait&&(cp&(1u<<(ty-Param)))){
   int skip=emit(Jump),entry=h->no,old=live;
   Thunk here{0,live,ty,false,false,thunk};thunk=&here;
   here.save=bind(-1,U64);int first=h->nl;bind(-1,ty);
   emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32|OwnFrame);
   emit(Load,first);leave();thunk=here.outer;live=old;patch(skip);
   emit(CodeAddr,entry);emit(Pack,1);return;}
  fail(4,x);return;}
 int impl=implOf(*this,trait,ty);
 if(impl>=0){
 Decl&o=d[impl];
 bool full=o.ops==d[trait].ops; // with a default body the record needs a mix of both
 if(!params&&!o.bounds&&full){emit(ImplTable,impl,d[trait].ops);return;}
 int args[MaxFields]={},old=live;
 if(!types.unify(o.types[0],ty,args)){fail(4,x);return;}
 if(params&&types.subst(o.types[1],args)!=params){fail(4,x);return;}
 if(!o.bounds){
 if(full){emit(ImplTable,impl,d[trait].ops);return;}
 for(int s=1;s<=d[trait].ops;s++)emit(Address,supplied(impl,trait+s,x));
 emit(Pack,d[trait].ops);return;}
 dictionaries(o,args,x,level+1);emit(Pack,o.bounds);
 int state=bind(-1,U64);emit(Store,state);
 for(int s=1;s<=d[trait].ops;s++)emit(Address,supplied(impl,trait+s,x));
 emit(Load,state);emit(Pack,d[trait].ops+1);live=old;return;}
 // Eq, Ord and Clone of built-in and derived types have no impl to point at. Wrap the operation.
 if(trait==CloneTrait){
  int decl=nominal(ty),m=decl>=0?method(decl,d[CloneTrait+1].name):-1;
  if(m>=0&&(d[m].tag!=Fn||d[m].count!=1||d[m].muts||d[m].fallible||d[m].needs))m=-1;
  int skip=emit(Jump),entry=h->no,old=live;
  Thunk here{0,live,ty,false,false,thunk};thunk=&here;
  here.save=bind(-1,U64);int first=h->nl;bind(-1,ty);
  emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32|OwnFrame);
  emit(Load,first);
  if(m>=0)invoke(m,x,0,-1,ty,0,ty,false);
  else if(types.kind(ty)==SliceOf&&!callable(*this,ty))owned(ty,1);
  else if(linear(ty)||!cloned(*this,ty,d[CloneTrait+1].name))fail(4,x);
  leave();thunk=here.outer;live=old;patch(skip);
  emit(CodeAddr,entry);emit(Pack,1);return;}
 bool eq=trait==EqTrait;
 if(!eq&&trait!=OrdTrait){fail(4,x);return;}
 int skip=emit(Jump),entry=h->no,old=live;
 Thunk here{0,live,eq?(int)Bool:Named+OrderingItem,false,false,thunk};thunk=&here;
 here.save=bind(-1,U64);int first=h->nl;bind(-1,ty);bind(-1,ty);
 emit(EnterClosure,here.save,U(unsigned(first))|U(2)<<32|OwnFrame);
 emit(Load,first);emit(Load,first+1);
 if(eq)alike(ty,x,level+1);else ordering(ty,x,level+1);
 leave();thunk=here.outer;live=old;patch(skip);
 emit(CodeAddr,entry);
 if(eq){emit(Pack,1);return;}
 skip=emit(Jump);entry=h->no;
 Thunk check{0,live,Bool,false,false,thunk};thunk=&check;
 check.save=bind(-1,U64);first=bind(-1,ty);
 emit(EnterClosure,check.save,U(unsigned(first))|U(1)<<32|OwnFrame);
 emit(Load,first);unorderedValue(*this,ty,x,level+1);
 leave();thunk=check.outer;live=old;patch(skip);
 emit(CodeAddr,entry);emit(Pack,2);}
// Pushes a dictionary for every bound of a declaration.
D void Lower::dictionaries(Decl&target,const int*bound,int x,int level){
 for(int j=0;j<target.bounds;j++){
 int own=types.b(target.bound[j]);
 // No type can name an untyped literal. It is a number, so its word is all of it.
 if(types.b(own)==Unit&&loose(types.subst(types.a(own),bound))){emit(Push);continue;}
 int q=types.subst(target.bound[j],bound);
 if(types.b(own)==Unit&&target.member&&!(target.copied>>(types.a(own)-Param)&1)&&!separable(types.a(types.b(q)))){fail(5,x);return;}
 dictionary(types.a(q)-Named,types.a(types.b(q)),x,level,types.b(types.b(q)));}}
// Calls an operation for a type. Its count arguments are on the stack.
D void Lower::apply(int trait,int slot,int ty,int count,int x,int level,int params){
 int impl=param(ty)?-1:implOf(*this,trait,ty);
 dictionary(trait,ty,x,level,params);
 if(impl>=0)emit(Invoke,supplied(impl,trait+1+slot,x),count+1);
 else emit(CallSlot,count+1,slot);}
D __noinline__ int Lower::boundReceiver(int name){
 Cursor c{*this,name,self};
 int n=0;
 for(int q=self->generic;q&&n<self->generics;q=c.nextGeneric(q),n++)
 if(same(q,name))return Param+n;
 return 0;}
// The trait operation that `value.name(..)` means, as its Sig, -1 without one, or -2 if two traits offer it.
D int Lower::traitMethod(int ty,int name){
 if(param(ty)){
 auto among=[&](Decl&o){
 int found=-1;
 for(int j=0;j<o.bounds;j++)if(types.a(types.b(o.bound[j]))==ty){
 int s=::operation(*this,types.a(o.bound[j])-Named,name);if(s<0||s==found)continue;
 if(found>=0)return -2;
 found=s;}
 return found;};
 if(ty==SelfType)return self->owner<0?-1:(::operation(*this,self->owner,name));
 int s=among(*self);
 if(s==-1&&self->owner>=0&&d[self->owner].tag==Impl)s=among(d[self->owner]);
 unsigned cp=self->copied|(self->owner>=0&&d[self->owner].tag==Impl?d[self->owner].copied:0u);
 if(s==-1&&(cp&(1u<<(ty-Param)))&&eq(name,"clone"))return CloneTrait+1;
 return s;}
 return implOperation(*this,ty,name);}
// Operations such as MapKeyMatch.skip_first mention only Self. Obtain K
// from the receiver's bound or instantiate the impl header with its type.
D __noinline__ int receiverArgs(Lower&l,int trait,int ty,int*bound,int x){
 int list=0;
 if(ty==SelfType)list=l.ownParams(l.d[trait]);
 else if(param(ty)){
 for(int pass=0;pass<2&&!list;pass++){
 if(pass&&(l.self->owner<0||l.d[l.self->owner].tag!=Impl))break;
 Decl&o=pass?l.d[l.self->owner]:*l.self;
 for(int j=0;j<o.bounds;j++){
 int q=o.bound[j],tail=l.types.b(q);
 if(l.types.a(q)==Named+trait&&l.types.a(tail)==ty)list=l.types.b(tail);}}}
 else{
 int i=implOf(l,trait,ty),args[MaxFields]={};
 if(i>=0&&l.types.unify(l.d[i].types[0],ty,args))list=l.types.subst(l.d[i].types[1],args);}
 int k=0;
 for(int q=list;q;q=l.types.b(q)){
 int arg=l.types.a(q);
 if(k==MaxFields-1||(bound[k]&&bound[k]!=arg)){l.fail(4,x);return 0;}
 bound[k++]=arg;}
 if(!k||k!=l.d[trait].generics)l.fail(4,x);
 return list;}
// receiver: the node before the dot, or 0. Its value is on the stack already, with type ty,
// unless the operation takes it as mut.
D __noinline__ int Lower::traitCall(int sig,int x,int&args,int receiver,int ty,int want,bool handled,int target){
 Decl&v=d[sig];int bound[MaxFields]={},n=0,base=pending;
 if(v.fallible&&!handled)fail(9,x);
 if(v.optional)supply(sig,args,receiver!=0);
 bound[MaxFields-1]=target;
 if(receiver){
 if(!v.count){fail(4,x);return Bottom;}
 if(v.muts&1){if(!writable(receiver))fail(4,x);ty=place(receiver);}
 else if(v.moves&1)owned(ty,1);
 else if((node(receiver).op==Index||node(receiver).op==Member)&&!types.isSlice(v.types[0]))isolateRead(receiver,sig,args);
 if(!types.unify(v.types[0],ty,bound))fail(4,x);
 pending=base+1;n=1;}
 else if(want&&open(v.ret,bound)&&!types.unify(v.ret,want,bound))bound[MaxFields-1]=0;
 int params=0;
 for(int z=args;z&&!r->error;z=node(z).next){
 if(v.generics&&!params&&bound[MaxFields-1])params=receiverArgs(*this,v.owner,bound[MaxFields-1],bound,x);
 if(n>=v.count){fail(4,x);return Bottom;}
 if((v.muts>>n&1)!=(node(z).op==Mut))fail(4,node(z).pos);
 argument(z,v.types[n],bound,1,v.moves>>n&1);
 if(!(v.moves>>n&1)&&!types.isSlice(v.types[n]))indexedArgument(z,sig);
 n++;}
 target=bound[MaxFields-1];
 if(n!=v.count||!target){fail(4,x);return Bottom;}
 for(int q=0;q<v.needs;q++)authority(v.need[q],x);
 if(v.generics&&!params)params=receiverArgs(*this,v.owner,target,bound,x);
 apply(v.owner,v.slot,target,n+v.needs,x,0,params);
 if(v.fallible)emit(PushError);
 raised=v.fails;
 return types.subst(v.ret,bound);}
// Comparing a single-field derived struct gives exactly the comparison
// of its field. Project both operands through the whole chain, saving only
// the right operand. Stop before a custom impl or a non-derived type.
template<class L> D __noinline__ int projectComparison(L&l,int ty,int x,int trait,int flag,int&level){
 int args[MaxFields]={},depth=0;
 while(!l.r->error){
   int id=l.nominal(ty,args);
   if(id<0)break;
   Decl&v=l.d[id];
   if(v.tag!=Struct||v.count!=1||!(v.flags&flag)||implOf(l,trait,ty)>=0)break;
   if(++level>32){l.fail(8,x);return ty;}
   ty=l.types.subst(v.types[0],args);depth++;
 }
 if(depth&&!l.r->error){
   int tmp=l.bind(-1,ty);if(l.r->error)return ty;
   for(int j=0;j<depth;j++)l.emit(Field,0);
   l.emit(Store,tmp);
   for(int j=0;j<depth;j++)l.emit(Field,0);
   l.emit(Load,tmp);l.live--;
 }
 return ty;}
// Stack: left, right -> Ordering, field by field and variant by variant.
D __noinline__ void Lower::ordering(int ty,int x,int level){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(ty>=Named)ty=projectComparison(*this,ty,x,OrdTrait,DeriveOrd,level);
 if(r->error)return;
 int kind=types.kind(ty),args[MaxFields]={},decl=nominal(ty,args);
 if(param(ty)||(decl>=0&&implOf(*this,OrdTrait,ty)>=0)){apply(OrdTrait,0,ty,2,x,level);return;}
 int old=live,left=bind(-1,ty),right=bind(-1,ty),done=-1;
 emit(Store,right);emit(Store,left);
 // Leaves with an answer unless the two words are equal.
 auto word=[&](int of){
 int a=bind(-1,of),b=bind(-1,of);emit(Store,b);emit(Store,a);
 emit(Load,a);emit(Load,b);emit(Eq,of);int differ=emit(Zero),same=emit(Jump);patch(differ);
 emit(Load,a);emit(Load,b);emit('>',of);emit(Push,0,2);emit('*',U64);done=emit(Jump,done);patch(same);live-=2;};
 auto part=[&](int slot,int of){
 emit(Load,left);emit(Field,slot);emit(Load,right);emit(Field,slot);
 ordering(types.subst(of,args),x,level+1);
 int got=bind(-1,U64);emit(Store,got);emit(Load,got);emit(Push,0,1);emit(Eq,U64);
 int differ=emit(Zero),same=emit(Jump);patch(differ);emit(Load,got);done=emit(Jump,done);patch(same);live--;};
 if(integer(ty)||ty==Bool){emit(Load,left);emit(Load,right);word(ty==Bool?(int)U64:ty);}
 else if(floating(ty)){
 // Ordering = 1 + (a>b) + isnan(a) - (a<b) - isnan(b).
 // Comparisons with NaN are false, so two NaNs compare equal.
 emit(Push,0,1);
 emit(Load,left);emit(Load,right);emit('>',ty);emit('+',U64);
 emit(Load,left);emit(Dup);emit(Ne,ty);emit('+',U64);
 emit(Load,left);emit(Load,right);emit('<',ty);emit('-',U64);
 emit(Load,right);emit(Dup);emit(Ne,ty);emit('-',U64);done=emit(Jump,done);}
 else if(ty==Unit){} // All unit values compare equal.
 else if(ty==Str){emit(Load,left);emit(Load,right);emit(RtOp,RtStrCmp);done=emit(Jump,done);}
 else if(kind==TupleOf){int n=0;for(int q=types.a(ty);q;q=types.b(q))part(n++,types.a(q));}
 else if(decl<0||(decl!=OptionItem&&decl!=ResultItem&&!(d[decl].flags&DeriveOrd)))fail(4,x);
 else if(d[decl].tag==Struct)for(int j=0;j<d[decl].count;j++)part(j,d[decl].types[j]);
 else{
 Decl&e=d[decl];
 emit(Load,left);if(e.arity)emit(Field,0);emit(Load,right);if(e.arity)emit(Field,0);word(U64);
 for(int v=0;v<e.count&&e.arity;v++){
 if(!e.width(v))continue;
 emit(Load,left);emit(Field,0);emit(Push,0,v);emit(Eq,U64);int next=emit(Zero);
 for(int j=0;j<e.width(v);j++)part(j+1,e.params[e.types[v]+j]);
 patch(next);}}
 emit(Push,0,1);patchChain(done);live=old;}
// Structural equality for tuples, arrays and types with @derive(Eq), expanded in line.
// Stack: left, right -> bool.
D __noinline__ void Lower::alike(int ty,int x,int level){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(ty>=Named)ty=projectComparison(*this,ty,x,EqTrait,DeriveEq,level);
 if(r->error)return;
 int kind=types.kind(ty),args[MaxFields]={},decl=nominal(ty,args);
 if(ty==Unit){emit(Drop);emit(Drop);emit(Push,0,1);return;}
 if(param(ty)||(decl>=0&&implOf(*this,EqTrait,ty)>=0)){apply(EqTrait,0,ty,2,x,level);return;}
 if(decl<0&&kind!=TupleOf&&kind!=ArrayOf&&kind!=SliceOf){equal(ty,x);return;}
 // Option and Result, the last two declarations, compare whenever their contents do.
 if(decl>=0&&decl!=OptionItem&&decl!=ResultItem&&!(d[decl].flags&DeriveEq)){fail(4,x);return;}
 if(decl>=0&&d[decl].tag==Enum&&!d[decl].arity){emit(Eq,U64);return;}
 int old=live,left=bind(-1,ty),right=bind(-1,ty),miss=-1;
 emit(Store,right);emit(Store,left);
 auto part=[&](int slot,int of){
 emit(Load,left);emit(Field,slot);emit(Load,right);emit(Field,slot);
 alike(types.subst(of,args),x,level+1);miss=emit(Zero,miss);};
 if(kind==ArrayOf||kind==SliceOf){
 int id=bind(-1,U64);emit(Push);emit(Store,id);
 if(kind==SliceOf){emit(Load,left);length(ty);emit(Load,right);length(ty);emit(Eq,U64);miss=emit(Zero,miss);}
 int start=emit(Load,id);emit(Load,left);length(ty);emit('<',U64);int end=emit(Zero);
 emit(Load,left);emit(Load,id);at(ty);emit(Load,right);emit(Load,id);at(ty);
 alike(types.a(ty),x,level+1);miss=emit(Zero,miss);
 emit(Load,id);emit(Push,0,1);emit('+',U64);emit(Store,id);emit(Jump,start);patch(end);}
 else if(kind==TupleOf){int n=0;for(int q=types.a(ty);q;q=types.b(q))part(n++,types.a(q));}
 else if(d[decl].tag==Struct)for(int j=0;j<d[decl].count;j++)part(j,d[decl].types[j]);
 else{
 Decl&e=d[decl];int done=-1;
 emit(Load,left);emit(Field,0);emit(Load,right);emit(Field,0);emit(Eq,U64);miss=emit(Zero,miss);
 for(int v=0;v<e.count;v++){
 if(!e.width(v))continue;
 emit(Load,left);emit(Field,0);emit(Push,0,v);emit(Eq,U64);int next=emit(Zero);
 for(int j=0;j<e.width(v);j++)part(j+1,e.params[e.types[v]+j]);
 done=emit(Jump,done);patch(next);}
 patchChain(done);}
 emit(Push,0,1);
 if(miss>=0){int end=emit(Jump);patchChain(miss);emit(Push);patch(end);}
 live=old;}
