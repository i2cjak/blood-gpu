#pragma once
D int showTrait(Lower&l);
D __noinline__ void showOperation(Lower&l,int ty,int x,int level);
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
// unordered. Never read the payload of another variant. Returns false for
// a type without such fields: the answer is then a constant.
D __noinline__ bool unorderedValue(Lower&l,int ty,int x,int level){
 if(l.r->error)return true;
 if(level>32||stackLow(l.top)){l.fail(8,x);return true;}
 int args[MaxFields]={},decl=l.nominal(ty,args);
 if(param(ty)||(decl>=0&&implOf(l,OrdTrait,ty)>=0)){l.apply(OrdTrait,1,ty,1,x,level);return true;}
 if(floating(ty)){l.emit(Dup);l.emit(Ne,ty);return true;}
 if(integer(ty)||ty==Unit||ty==Bool||ty==Str){l.emit(Drop);l.emit(Push);return false;}
 int old=l.live,begin=l.h->no,id=l.bind(-1,ty),done=-1,peak=0;
 l.emit(Store,id);
 bool derived=decl>=0; // see alike()
 auto part=[&](int slot,int of){
   of=l.types.subst(derived?l.under(of):of,args);
   int start=l.emit(Load,id);l.emit(Field,slot);
   if(unorderedValue(l,of,x,level+1)){l.emit(Not);done=l.emit(Zero,done);}else l.h->no=start;
   peak=vacate(l,id+1,peak);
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
 if(done<0){l.h->no=begin;l.emit(Drop);}
 l.emit(Push);
 if(done>=0){int end=l.emit(Jump);l.patchChain(done);l.emit(Push,0,1);l.patch(end);}
 l.live=old;if(l.h->nl<peak)l.h->nl=peak;
 return done>=0;}
// Reports an argument that is not Copy for a type parameter that asks for it, as Owner::copies would say. A type
// parameter of the caller is left to copier(). Goes through the parts depth first: path holds the structs, enums, tuples
// and results being looked at, and next where each goes on, a part's number or the rest of a tuple's list. What was gone
// through to its end is Copy wherever it comes up again, see Types::isCopy, so each type is entered once. When path is
// full, its innermost type is looked at alone, and then all from the start, which finds it done. It ends: a type that
// meets itself is refused, as Blood does whatever it derives, and one that grows runs into Steps or fills the table.
D __noinline__ void Lower::copyable(Decl&target,const int*args,int x){
 constexpr int Room=18,Steps=65536;
 int path[Room],next[Room];
 auto scalar=[](int ty){return ty<Named&&ty!=Str;}; // or a parameter
 auto named=[&](int ty){return ty<Composite||types.kind(ty)==Instance;};
 auto core=[&](int ty){for(int kind;ty=under(ty),(kind=types.kind(ty))==OptionOf||kind==ArrayOf;)ty=types.a(ty);return ty;};
 for(unsigned left=target.copied;left;left&=left-1){
 int n=0,arg=args[__ffs(left)-1],ty=arg,steps=0;bool again=false;
 while(ty||n||again){
 if(!ty&&!n){ty=arg;again=false;}
 if(!ty){ // the next part of the innermost one
 int at=path[n-1];
 if(!named(at)){
 int rest=next[n-1];if(!rest){n--;types.setCopy(at);continue;}
 ty=types.a(rest);next[n-1]=types.b(rest);}
 else{
 Decl&e=d[(at<Composite?at:types.a(at))-Named];Members&parts=e.tag==Struct?e.types:e.params;
 int count=e.tag==Struct?e.count:e.arity,q=next[n-1];
 // Scalars were checked where e is declared.
 while(q<count&&scalar(parts[q])&&!param(parts[q]))q++;
 if(q>=count){n--;types.setCopy(at);continue;}
 int own[MaxFields]={},j=0;for(int list=at<Composite?0:types.b(at);list&&j<MaxFields;list=types.b(list))own[j++]=types.a(list);
 ty=types.subst(core(parts[q]),own);
 if(!ty){fail(8,x);return;}
 next[n-1]=q+1;}}
 ty=loose(ty)?U64:core(ty);
 int kind=types.kind(ty),list=kind==TupleOf?types.a(ty):kind==ResultOf?applied(ty):0;
 if(kind==SliceOf||kind==FnOf||kind==BareFnOf||kind==SimdOf||scalar(ty)||(kind==TupleOf&&!list)||(ty!=Str&&types.isCopy(ty))){ty=0;continue;}
 if(++steps>Steps||(kind==ResultOf&&!list)){fail(8,x);return;}
 if(!list){
 int decl=ty<Composite?ty-Named:kind==Instance?types.a(ty)-Named:-1;
 if(decl<0||!(d[decl].flags&Copied)){fail(4,x);return;}
 for(int j=0;j<n;j++)if(path[j]==ty){fail(4,x);return;}}
 if(n==Room){again=true;ty=path[Room-1];list=types.kind(ty)==TupleOf?types.a(ty):types.kind(ty)==ResultOf?applied(ty):0;n=0;}
 next[n]=list;path[n++]=ty;ty=0;}}}
// Pushes what a Copy bound passes for ty, see copierType.
D __noinline__ void Lower::copier(int ty,int x,bool checked){
 if(param(ty)){fail(4,x);return;}
 if(!record(ty)&&types.kind(ty)!=BufOf){emit(Push);return;}
 // The copy of a Box<T> needs the copier of T, which lies in this frame.
 int skip=emit(Jump),entry=h->no,old=live;
 Thunk here{0,live,ty,false,false,thunk};thunk=&here;
 here.save=bind(-1,U64);int first=bind(-1,ty);
 int enter=emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32);
 emit(Load,first);
 // A checked Copy record cannot own a buffer. Unconstrained copiers
 // (e.g. Vec.filled) still need separate() to look for nested buffers.
 if(checked)duplicate(ty);else separate(ty,x);
 if(!here.captured)h->ir[enter].val|=OwnFrame;
 leave();thunk=here.outer;live=old;patch(skip);
 emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);}
// Derived std.Hash (64-bit wrapping FNV-1a over variant index and fields, matching std.meta.derive_hash).
// Stack: value -> u64.
D __noinline__ void derivedHash(Lower&l,int trait,int ty,int x,int level){
 if(l.r->error)return;
 if(level>32||stackLow(l.top)){l.fail(8,x);return;}
 constexpr U FnvBasis=14695981039346656037ull,FnvPrime=1099511628211ull;
 auto mix=[&](){l.emit('^',U64);l.emit(Push,0,FnvPrime);l.emit(Num::Intrinsic,U64,Num::WrapMul);};
 if(l.types.kind(ty)==ArrayOf){
 int old=l.live,arr=l.bind(-1,ty),acc=l.bind(-1,U64),idx=l.bind(-1,U64);
 l.emit(Store,arr);l.emit(Push,0,FnvBasis);l.emit(Store,acc);l.emit(Push);l.emit(Store,idx);
 int start=l.emit(Load,idx);l.emit(Load,arr);l.length(ty);l.emit('<',U64);int end=l.emit(Zero);
 l.emit(Load,acc);l.emit(Load,arr);l.emit(Load,idx);l.at(ty);
 int elem=l.types.a(ty);
 if(l.types.kind(elem)==ArrayOf)derivedHash(l,trait,elem,x,level+1);
 else l.apply(trait,0,elem,1,x,level+1);
 mix();l.emit(Store,acc);
 l.emit(Load,idx);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,idx);l.emit(Jump,start);l.patch(end);
 l.emit(Load,acc);l.live=old;return;}
 int args[MaxFields]={},decl=l.nominal(ty,args);
 if(decl<0||!(l.d[decl].flags&DeriveHash)||(l.d[decl].flags&Linear)){l.fail(4,x);return;}
 Decl&e=l.d[decl];
 if(e.tag==Enum&&!e.arity){l.emit(Push,0,FnvBasis);mix();return;}
 if(e.tag==Struct&&!e.count){l.emit(Drop);l.emit(Push,0,FnvBasis);return;}
 int old=l.live,val=l.bind(-1,ty),acc=l.bind(-1,U64);
 l.emit(Store,val);l.emit(Push,0,FnvBasis);l.emit(Store,acc);
 auto field=[&](int slot,int of){
 int fty=l.types.subst(l.under(of),args);
 l.emit(Load,acc);l.emit(Load,val);l.emit(Field,slot);
 if(l.types.kind(fty)==ArrayOf)derivedHash(l,trait,fty,x,level+1);
 else l.apply(trait,0,fty,1,x,level+1);
 mix();l.emit(Store,acc);};
 if(e.tag==Struct){for(int j=0;j<e.count&&!l.r->error;j++)field(j,e.types[j]);}
 else{
 int done=-1;
 for(int v=0;v<e.count&&!l.r->error;v++){
 l.emit(Load,val);l.emit(Field,0);l.emit(Push,0,v);l.emit(Eq,U64);int next=l.emit(Zero);
 l.emit(Load,acc);l.emit(Push,0,v);mix();l.emit(Store,acc);
 for(int j=0;j<e.width(v)&&!l.r->error;j++)field(j+1,e.params[e.types[v]+j]);
 done=l.emit(Jump,done);l.patch(next);}
 l.patchChain(done);}
 l.emit(Load,acc);l.live=old;}
// Pushes the dictionary of std.BitFlags for an enum that derives it: to_mask and all_mask. False if this
// is another trait or type. ref/blood/std/bit/bitflags.blood:30
D __noinline__ bool flagMasks(Lower&l,int trait,int ty){
 int decl=l.nominal(ty);
 if(decl<0||!(l.d[decl].flags&DeriveBits)||l.d[trait].space!=StdSpace||!l.eq(l.d[trait].name,"BitFlags")||l.d[trait].ops!=2)return false;
 Decl&e=l.d[decl];if(e.tag!=Enum||e.arity||e.flags&Linear||e.count>64)return false;
 for(int all=0;all<2;all++){
 int skip=l.emit(Jump),entry=l.h->no,old=l.live;
 Thunk here{0,l.live,U64,false,false,l.thunk};l.thunk=&here;
 here.save=l.bind(-1,U64);int first=l.h->nl;if(!all)l.bind(-1,ty);
 l.emit(EnterClosure,here.save,U(unsigned(first))|U(!all)<<32|OwnFrame);
 if(all)l.emit(Push,0,e.count==64?~0ull:(1ull<<e.count)-1);
 else{l.emit(Push,0,1);l.emit(Load,first);l.emit(Num::Intrinsic,U64,Num::WrapShl);}
 l.leave();l.thunk=here.outer;l.live=old;l.patch(skip);
 l.emit(CodeAddr,entry);}
 l.emit(Pack,2);return true;}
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
 if(!params&&!o.bounds&&!o.layouts&&!o.typeIds&&full){emit(ImplTable,impl,d[trait].ops);return;}
 int args[MaxFields]={},old=live;
 if(!types.unify(o.types[0],ty,args)){fail(4,x);return;}
 if(params&&types.subst(o.types[1],args)!=params){fail(4,x);return;}
 if(!o.bounds&&!o.layouts&&!o.typeIds){
 if(full){emit(ImplTable,impl,d[trait].ops);return;}
 for(int s=1;s<=d[trait].ops;s++)emit(Address,supplied(impl,trait+s,x));
 emit(Pack,d[trait].ops);return;}
 dictionaries(o,args,x,level+1);
 int extra=(o.layouts|o.typeIds)?layoutArguments(*this,impl,args,x):0;
 emit(Pack,o.bounds+extra);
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
  if(m>=0){targetCall={m,x,0,-1,ty,0,ty,false};invoke();}
  else if(types.kind(ty)==SliceOf&&!callable(*this,ty))owned(ty,1);
  else if(linear(ty)||!cloned(*this,ty,d[CloneTrait+1].name))fail(4,x);
  leave();thunk=here.outer;live=old;patch(skip);
  emit(CodeAddr,entry);emit(Pack,1);return;}
 if(trait>=0&&d[trait].space==StdSpace&&eq(d[trait].name,"Hash")&&d[trait].ops==1){
  int skip=emit(Jump),entry=h->no,old=live;
  Thunk here{0,live,U64,false,false,thunk};thunk=&here;
  here.save=bind(-1,U64);int first=bind(-1,ty);
  int enter=emit(EnterClosure,here.save,U(unsigned(first))|U(1)<<32);
  emit(Load,first);derivedHash(*this,trait,ty,x,level+1);
  if(!here.captured)h->ir[enter].val|=OwnFrame;
  leave();thunk=here.outer;live=old;patch(skip);
  emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);return;}
 bool eq=trait==EqTrait;
 if(!eq&&trait!=OrdTrait){
 if(trait>=0&&flagMasks(*this,trait,ty))return;
 if(trait!=showTrait(*this)){fail(4,x);return;}
 showOperation(*this,ty,x,level);return;}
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
 if(target.copied)copyable(target,bound,x);
 for(int j=0;j<target.bounds;j++){
 int own=types.b(target.bound[j]);
 // No type can name an untyped literal. It is a number, so its word is all of it.
 if(types.b(own)==Unit){
 // A copier key always names a single parameter. Only a parameter of
 // the caller can match a held copier and need dictionary forwarding.
 int t=types.a(own);if(!param(t)){fail(4,x);return;}
 int ty=bound[t-Param];
 if(loose(ty)){emit(Push);continue;}
 if(ty&&!param(ty)&&(target.copied>>(t-Param)&1)){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 copier(ty,x,true);continue;}}
 int q=types.subst(target.bound[j],bound);
 if(!q){fail(loose(types.subst(types.a(own),bound))?4:8,x);return;}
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
// The same for a trait that the type derives: it has no impl to find. Not in line, since calls nest.
D __noinline__ int derivedOperation(Lower&l,int ty,int name){
 int decl=l.nominal(ty),flags=decl<0||l.d[decl].flags&Linear?0:l.d[decl].flags,s=-1;
 if(flags&DeriveEq)s=::operation(l,EqTrait,name);
 if(s<0&&flags&DeriveOrd)s=::operation(l,OrdTrait,name);
 if(s<0&&flags&DeriveShow&&l.eq(name,"show")){int trait=showTrait(l);if(trait>=0&&derivesShow(l,decl,trait))s=::operation(l,trait,name);}
 return s;}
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
 int s=implOperation(*this,ty,name);
 if(s==-1&&eq(name,"hash")){
  int decl=nominal(ty);
  if(decl>=0&&(d[decl].flags&DeriveHash)&&!(d[decl].flags&Linear))return implOperation(*this,U64,name);}
 return s==-1&&ty>=Named?derivedOperation(*this,ty,name):s;} // a number or str derives nothing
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
 else if(mayAlias(receiver)&&!types.isSlice(v.types[0]))isolateRead(receiver,sig,args,bound);
 if(!types.unify(v.types[0],ty,bound))fail(4,x);
 pending=base+1;n=1;}
 else if(want&&open(v.ret,bound)&&!types.unify(v.ret,want,bound))bound[MaxFields-1]=0;
 int params=0;
 for(int z=args;z&&!r->error;z=node(z).next){
 if(v.generics&&!params&&bound[MaxFields-1])params=receiverArgs(*this,v.owner,bound[MaxFields-1],bound,x);
 if(n>=v.count){fail(4,x);return Bottom;}
 if((v.muts>>n&1)!=(node(z).op==Mut))fail(4,node(z).pos);
 if(!(v.moves>>n&1))prepare(z,sig,bound);
 argument(z,v.types[n],bound,1,v.moves>>n&1);
 if(!(v.moves>>n&1)&&!types.isSlice(v.types[n]))readArgument(z,sig,bound);
 n++;}
 target=bound[MaxFields-1];
 if(n!=v.count||!target){fail(4,x);return Bottom;}
 for(int q=0;q<v.needs;q++)authority(v.need[q],x);
 if(v.generics&&!params)params=receiverArgs(*this,v.owner,target,bound,x);
 apply(v.owner,v.slot,target,n+v.needs,x,0,params);
 if(v.fallible)emit(PushError);
 if(v.muts||linear(v.ret)||v.views>>ViewHeld||(receiver&&(v.moves&1)))h->owns=1;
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
   ty=l.types.subst(l.under(v.types[0]),args);depth++;
 }
 if(depth&&!l.r->error){
   int tmp=l.bind(-1,ty);if(l.r->error)return ty;
   for(int j=0;j<depth;j++)l.emit(Field,0);
   l.emit(Store,tmp);
   for(int j=0;j<depth;j++)l.emit(Field,0);
   l.emit(Load,tmp);l.live--;
 }
 return ty;}
// std has Eq and Ord for tuples of up to so many parts.
constexpr int WideTuple=4;
// Stack: two words of a type -> leaves with an answer unless they are equal.
D __noinline__ int differs(Lower&l,int of,int done){
 int a=l.bind(-1,U64),b=l.bind(-1,U64);l.emit(Store,b);l.emit(Store,a);
 l.emit(Load,a);l.emit(Load,b);l.emit(Eq,of);int differ=l.emit(Zero),same=l.emit(Jump);l.patch(differ);
 l.emit(Load,a);l.emit(Load,b);l.emit('>',of);l.emit(Push,0,2);l.emit('*',U64);done=l.emit(Jump,done);l.patch(same);return done;}
// Stack: left, right -> Ordering, field by field and variant by variant.
D __noinline__ void Lower::ordering(int ty,int x,int level){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(ty>=Named)ty=projectComparison(*this,ty,x,OrdTrait,DeriveOrd,level);
 if(r->error)return;
 int kind=types.kind(ty),args[MaxFields]={},decl=nominal(ty,args);
 if(param(ty)||(decl>=0&&implOf(*this,OrdTrait,ty)>=0)){apply(OrdTrait,0,ty,2,x,level);return;}
 int old=live,left=bind(-1,ty),done=-1,peak=h->nl;bind(-1,ty);
 emit(Store,left+1);emit(Store,left);
 Decl*e=decl<0?nullptr:&d[decl];
 if(e&&decl!=OptionItem&&decl!=ResultItem&&!(e->flags&DeriveOrd))fail(4,x);
 else if(integer(ty)||ty==Bool||(e&&e->tag!=Struct)){
 for(int side=0;side<2;side++){emit(Load,left+side);if(e&&e->arity)emit(Field,0);}
 done=differs(*this,integer(ty)?ty:(int)U64,done);}
 else if(floating(ty)){
 // Ordering = 1 + (a>b) + isnan(a) - (a<b) - isnan(b).
 // Comparisons with NaN are false, so two NaNs compare equal.
 emit(Push,0,1);
 emit(Load,left);emit(Load,left+1);emit('>',ty);emit('+',U64);
 emit(Load,left);emit(Dup);emit(Ne,ty);emit('+',U64);
 emit(Load,left);emit(Load,left+1);emit('<',ty);emit('-',U64);
 emit(Load,left+1);emit(Dup);emit(Ne,ty);emit('-',U64);done=emit(Jump,done);}
 else if(ty==Unit){} // All unit values compare equal.
 else if(ty==Str){emit(Load,left);emit(Load,left+1);emit(RtOp,RtStrCmp);done=emit(Jump,done);}
 else if(!e&&kind!=TupleOf)fail(4,x);
 peak=vacate(*this,left+2,peak);
 int list=!e&&kind==TupleOf?types.a(ty):0;
 for(int v=0;v<(e&&e->tag!=Struct?e->arity?e->count:0:e||list)&&!r->error;v++){
 int next=-1,count=0;
 // The type of part j. Those of a tuple come in order.
 auto part=[&](int j){return !e?types.a(list):types.subst(under(e->tag==Struct?e->types[j]:e->params[e->types[v]+j]),args);};
 if(!e){for(int q=list;q;q=types.b(q))count++;if(count>WideTuple)fail(4,x);}
 else if(e->tag==Struct)count=e->count;
 else{if(!(count=e->width(v)))continue;emit(Load,left);emit(Field,0);emit(Push,0,v);emit(Eq,U64);next=emit(Zero);}
 // Three or more neighbours of one type take a loop, as operations are few as well. A record starts with its length, as
 // an array does.
 for(int j=0;j<count&&!r->error;){
 int of=part(j),to=j,end=0,low=h->nl;
 do{to++;if(!e)list=types.b(list);}while(to<count&&part(to)==of);
 int tag=e&&e->tag!=Struct;
 if(to-j>2){
 bind(-1,U64);emit(Push,0,j+tag);emit(Store,low);
 emit(Load,low);emit(Push,0,to+tag);emit('<',U64);end=emit(Zero);j=to-1;}
 for(;j<to&&!r->error;j++){
 for(int side=0;side<2;side++){
 emit(Load,left+side);
 if(end){emit(Load,low);emit(Index);}else emit(Field,j+(e&&e->tag!=Struct));}
 if(integer(of)||of==Bool)done=differs(*this,integer(of)?of:(int)U64,done);
 else{
 if(of==Str)emit(RtOp,RtStrCmp);else ordering(of,x,level+1);
 int got=bind(-1,U64);emit(Store,got);emit(Load,got);emit(Push,0,1);emit(Eq,U64);
 int differ=emit(Zero),same=emit(Jump);patch(differ);emit(Load,got);done=emit(Jump,done);patch(same);}
 peak=vacate(*this,low+(end>0),peak);live=old+2;}
 if(end){emit(Load,low);emit(Push,0,1);emit('+',U64);emit(Store,low);emit(Jump,end-3);patch(end);}}
 if(next>=0)patch(next);}
 emit(Push,0,1);patchChain(done);live=old;if(h->nl<peak)h->nl=peak;}
// Structural equality for tuples, arrays and types with @derive(Eq), expanded in line. Whatever is derived looks
// through a field that is written with a refined type, which has no == of its own. In a tuple or Option it has none.
// Stack: left, right -> bool.
D __noinline__ void Lower::alike(int ty,int x,int level){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(ty>=Named)ty=projectComparison(*this,ty,x,EqTrait,DeriveEq,level);
 if(r->error)return;
 int kind=types.kind(ty),args[MaxFields]={},decl=nominal(ty,args);
 if(ty==Unit){emit(Drop);emit(Drop);emit(Push,0,1);return;}
 if(param(ty)||((decl>=0||kind==BufOf)&&implOf(*this,EqTrait,ty)>=0)){apply(EqTrait,0,ty,2,x,level);return;}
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
 else if(kind==TupleOf){int n=0;for(int q=types.a(ty);q;q=types.b(q))part(n++,types.a(q));if(n>WideTuple)fail(4,x);}
 else if(d[decl].tag==Struct)for(int j=0;j<d[decl].count;j++)part(j,under(d[decl].types[j]));
 else{
 Decl&e=d[decl];int done=-1;
 emit(Load,left);emit(Field,0);emit(Load,right);emit(Field,0);emit(Eq,U64);miss=emit(Zero,miss);
 for(int v=0;v<e.count;v++){
 if(!e.width(v))continue;
 emit(Load,left);emit(Field,0);emit(Push,0,v);emit(Eq,U64);int next=emit(Zero);
 for(int j=0;j<e.width(v);j++)part(j+1,under(e.params[e.types[v]+j]));
 done=emit(Jump,done);patch(next);}
 patchChain(done);}
 emit(Push,0,1);
 if(miss>=0){int end=emit(Jump);patchChain(miss);emit(Push);patch(end);}
 live=old;}
