#pragma once
#include "abi.cuh"
#include "decimal.cuh"
#include "buf_ops.cuh"
#include "rt_ops.cuh"
enum Inst{Push=500,Load,Store,Drop,Jump,Zero,Ret,Invoke,Address,Dispatch,Write,Pack,Field,Length,Narrow,Bytes};
// Places and closures. An address is an ordinary word. It stays valid because
// records never move and a local whose address is taken stays in the frame.
enum PlaceOp{
 LocalAddr=760, // -> address of frame slot a
 FieldAddr,     // record -> address of field a
 IndexAddr,     // record, index -> address. Traps outside the bounds
 LoadInd,       // address -> word
 StoreInd,      // address, word -> nothing
 Dup,           // word -> word, word
 CodeAddr,      // -> address of operation a of this function
 FramePtr,      // -> rbp
 // Entered through CallSlot with a record [code, parent rbp] as last argument.
 // a=frame slot that keeps rsp, val=first parameter's local | count<<32 | OwnFrame.
 EnterClosure,
 LeaveClosure,  // a=the same slot, val: 0 value, 1 error, 2 value of a fallible closure
 ImplTable=776, // -> static record of the code of each operation, for impl a without bounds
 Slot=777,      // -> address of the word that belongs to item a, zero at start
 Constant=773,  // -> static string "true" or "false"
 // A slice is a buffer header {data, len, cap} that borrows the storage it covers.
 ViewArray, // array record -> slice of all its elements
 ViewAddr}; // slice, index -> address. Traps outside the bounds
// A closure that captures nothing can outlive its parent, so it gets a frame.
constexpr U OwnFrame=1ull<<63;
// Bytes: a=source offset, val=length | RawBytes, ByteData or CstrData | indentation to drop from each line << 40.
constexpr U RawBytes=1ull<<32,ByteData=1ull<<33; // text as it is; b"..", where an escape is one byte and $ is itself
constexpr U CstrData=1ull<<34; // static std.ffi.CStr and its terminated UTF-8 bytes
constexpr U StdFfiSpace=spaceOf("std.ffi");
constexpr int HeapWords=8<<20; // what the 64 MiB heap can hold
D constexpr bool number(int t){return integer(t)||floating(t);}
D constexpr bool param(int t){return t>=Param&&t<Param+MaxFields;}
// result: local with the value of a loop expression, or -1. state: its first state local.
struct LoopScope{int exits,continues,base,live,result=-1,ty=0,state=-1,states=0;};
// A closure body is emitted inside its parent. base counts the scope entries outside it.
// errors is the row of a fallible one.
struct Thunk{int save,base,ret;bool captured,fallible;Thunk*outer;int errors=0;bool inferErrors=false;};
struct Handler;
// Local.ref. ByAddress: the word is the address of the value. Alias: a borrowed record. Each: the same,
// named by a for loop. EachFresh: that of a list which no place holds, so it ends with the loop.
enum {ByAddress=1,Alias,Each,EachFresh};
constexpr int Pinned=-(1<<30); // weight of a local that must stay in the frame
#include "lower_vec.cuh"
struct Lower:Job{
 Function*h;Decl*self;int depth,*scope,live,pending;
 U top=stackAt(); // where this worker started
 LoopScope*loop=nullptr;
 Thunk*thunk=nullptr;
 // Set for the next expression only. 1: its value gets a new owner. 2: it leaves
 // the function. Reading a record from a place then has to copy it.
 // On the way back up it holds ~n when a Member or Call refers to n, see struct Node.
 int owning=0;
 int typeSteps=0,callSite=0; // per-function budget for recursive type walks and intrinsic error site
 short sizeCacheCap=0,sizeCacheUsed=0;
 D void refer(int n){owning=~n;}
 bool guard=false; // inside a match guard or a rule, which only reads
 bool captures=false; // the last closure used its parent's locals
 bool direct=false; // the next expression is an argument, where a closure may capture
 // Scope index of the first name bound by an or-pattern. Later alternatives reuse it.
 int reuse=-1;
 // Failures: lower_fail.cuh. accept is set for a call whose error the parent handles. The call
 // reports its error row in raised. expected is the type its value should have.
 Handler*handler=nullptr;
 bool accept=false,acting=false;
 int expected=0,raised=0,caught=-1,caughtRow=0;
 int floor=0; // not 0 in a default, which has no named local: those below are hidden, see Elsewhere
 int orElse=0,orWant=0; // else block of the for loop lowered next, and the type it should have
 D void patchChain(int link){
 while(link>=0&&!r->error){int prev=h->ir[link].a;patch(link);link=prev;}}
 D int emit(int op,int a=0,U value=0){
 if(h->no>=h->ops){fail(8,self->name);return 0;}
 int j=h->no++;h->ir[j]={op,a,value};return j;}
 // An operator of the source. Under @overflow(wrap) it wraps, and shifts mask their count.
 D void arithmetic(int op,int ty){
 if(self->flags&Wraps&&!floating(ty)){
 int w=op=='+'?Num::WrapAdd:op=='-'?Num::WrapSub:op=='*'?Num::WrapMul:op==Neg?Num::WrapNeg:op==Num::Shl?Num::WrapShl:op==Num::Shr?Num::WrapShr:-1;
 if(w>=0){emit(Num::Intrinsic,settle(ty),w);return;}}
 emit(op,ty);}
 D void patch(int j){h->ir[j].a=h->no;}
 // Copying a scalar can break no ownership rule. Anything else calls for own.cuh.
 D bool scalarType(int ty){ty=under(ty);return loose(ty)||(ty>0&&ty<Named&&ty!=Str&&!param(ty));}
 // Copied when it gets another owner, so there is nothing to follow: a scalar or an array of them.
 D bool copied(int ty){ty=under(ty);while(types.isArray(ty))ty=under(types.a(ty));return scalarType(ty);}
 D bool linear(int ty){
 for(int q=0;q<8&&ty>=Composite;q++){int k=types.kind(ty);if(k!=OptionOf&&k!=ArrayOf&&k!=Instance)return false;ty=types.a(ty);}
 return ty>=Named&&ty<Open&&d[ty-Named].flags&Linear;}
 // Around a loop: what a pass allocates may be released at its end, see region.cuh.
 D int heapMark(){
 // guardedValue scans backwards before the back edge is emitted. Keep
 // a barrier at loop entry even when no local is available for a mark.
 if(h->nl+4>=h->names){emit(HeapNop);return -1;}
 int id=hidden(U64);h->locals[id].weight=Pinned;h->mark=1;emit(HeapMark,id,h->nl);return id;}
 D void repeat(int start,int mark){if(mark>=0)emit(HeapReset,mark);emit(Jump,start);}
 U spelled=0; // one bit per spelling bound so far, so most other names need no scan
 D int bind(int name,int ty,int ref=0){
 if(h->nl>=h->names){fail(8,name);return 0;}
 if(name>=0){spelled|=mark(name);if(linear(ty))h->owns=1;}
 int j=h->nl++;scope[live++]=j;h->locals[j]={name,ty,thunk?Pinned:1,0,ref};return j;}
 // A local that code reaches by its number alone. It stays out of the scope, where every lookup would pass it.
 D int hidden(int ty){int old=live,j=bind(-1,ty);live=old;return j;}
 // The local at scope position j. A closure reads its parent's frame, whoever calls it.
 D int reach(int j){
 for(Thunk*q=thunk;q&&j<q->base;q=q->outer){q->captured=true;h->locals[scope[j]].weight=Pinned;}
 return scope[j];}
 D int seek(int name){
 if(!(spelled&mark(name)))return -1;
 for(int j=live-1;j>=floor;j--)if(same(name,h->locals[scope[j]].name))return reach(j);
 return -1;}
 D int lookup(int name){int j=seek(name);if(j<0){fail(10,name);return 0;}return j;}
 D void load(int id){emit(Load,id);if(h->locals[id].ref==ByAddress)emit(LoadInd);}
 D void address(int id){
 if(h->locals[id].ref==ByAddress)emit(Load,id);
 else{h->locals[id].weight=Pinned;emit(LocalAddr,id);}}
 D Node&node(int j){return h->tree[j];}
 // Adds the names of a dotted expression to q, unless it starts at a local.
 D bool dotted(int j,Path&q){
 int names[16];
 for(int n=0;n<16;j=node(j).a){
 int x=node(j).pos;names[n++]=x;
 if(node(j).op==Var){
 if(local(x))return false;
 if(self->owner>=0&&stateful(x))return false;
 while(n)q.add(*this,names[--n]);return true;}
 if(node(j).op!=Member)return false;}
 return false;}
 D bool stateful(int x){
 Decl&l=d[self->owner];if(l.tag==Layer&&!floor)for(int j=0;j<l.count+l.slot;j++)if(same(l.fields[j],x))return true;
 return false;}
 // Function x declared on type decl: in the namespace of the type, or in this one.
 D int method(int decl,int x){
 int j=entry(d[decl].name,x,d[decl].space);
 return j<0&&home!=d[decl].space?entry(d[decl].name,x,home):j;}
 // The same for x.name() on a value of the type. Blood finds none that a priv type of another file declares, nor
 // one of a priv type outside every namespace, even in its own file. Those of its traits it does find.
 D int dotMethod(int decl,int x){return d[decl].flags&Priv&&(!d[decl].space||foreign(decl))?-1:method(decl,x);}
// A method of a built-in type is a plain function of a std namespace, when std is compiled in.
 D __noinline__ int builtin(int ty,int x){
 int e=types.kind(ty)==BufOf?types.a(ty):types.elem(ty);
 // std declares methods of a scalar as std.u8.name.
 static constexpr const char*scalars[]={"std.bool","std.u8","std.u64","std.i64","std.u16","std.u32","std.i8","std.i16","std.i32","std.f32","std.f64"};
 static_assert(Byte==Bool+1&&U64==Bool+2&&I64==Bool+3&&U32==U16+1&&I8==U16+2&&I16==U16+3&&I32==U16+4&&F32==U16+5&&F64==U16+6);
 const char*w[2]={ty>=Bool&&ty<=I64?scalars[ty-Bool]:ty>=U16&&ty<=F64?scalars[ty-U16+4]:ty==F16?"std.f16":types.kind(ty)==BufOf?"std.buf":e?"std.slice":ty==Str?"std.str":nullptr,e==Byte&&!types.isArray(ty)?"std.bytes":ty==Str?"std.text":nullptr};
 for(int j=0;j<2&&w[j];j++){
 U space=14695981039346656037ull; // as Names::extend
 for(const char*q=w[j];*q;q++)space=(space^(unsigned char)*q)*1099511628211ull;
 int f=entry(x,0,space);if(f>=0&&!(f<base&&d[f].failure))return f;}
 return -1;}
 // The declaration that expression j names, -2 when it starts at a local, or -1.
 // Out of line: calls nest, and its paths would stay in the frame of each.
 D __noinline__ int head(int j){
 if(node(j).op==TypeName)return nominal(node(j).a);
 Path q;
 if(node(j).op==Member){if(!dotted(node(j).a,q))return -2;}
 else{Path local;if(node(j).op!=Var)return -1;if(!dotted(j,local))return -2;}
 int f=q.find(*this,node(j).pos);
 return f<0&&node(j).op==Member&&upper(node(node(j).a).pos)?nested(j):f;}
 // The service or type T.Name.
 D __noinline__ int nested(int j){
 Path above;int a=node(j).a;
 if(node(a).op==Member&&!dotted(node(a).a,above))return -2;
 return above.find(*this,node(a).pos,node(j).pos);}
 // Function x of the namespace that expression j names, -1 without one, -2 when j is a value.
 D __noinline__ int pathCall(int j,int x){Path q;if(!dotted(j,q))return -2;int f=q.find(*this,x);return f<0?-1:f;}
 // The declaration behind a struct or enum type, and its type arguments.
 D __noinline__ int nominal(int ty,int*args=nullptr){
 if(types.kind(ty)==Instance){
 if(args){int n=0;for(int q=types.b(ty);q&&n<MaxFields;q=types.b(q))args[n++]=types.a(q);}
 ty=types.a(ty);}
 // Option and Result are declared by the prelude in compiler.cu.
 else if(types.kind(ty)==OptionOf||types.kind(ty)==ResultOf){
 if(args){args[0]=types.a(ty);args[1]=types.b(ty);}
 ty=Named+(types.kind(ty)==OptionOf?OptionItem:ResultItem);}
 return ty>=Named&&ty<Named+r->nf?ty-Named:-1;}
 // Declaration decl with the type arguments of a written list, see Call in tree.cuh.
 D __noinline__ int applied(int decl,int list,int x){
 int args[MaxFields]={},n=0;
 for(;list;list=node(list).next){if(n>=d[decl].generics){fail(4,x);return Bottom;}args[n++]=node(list).a;}
 return instance(decl,args,x);}
 // The list of type arguments of a type, or 0.
 D int applied(int ty){int k=types.kind(ty);return k==Instance?types.b(ty):k==OptionOf?types.make(Cons,types.a(ty)):k==ResultOf?types.make(Cons,types.a(ty),types.make(Cons,types.b(ty))):0;}
 D int instance(int decl,const int*args,int x){
 int list=0;
 for(int q=d[decl].generics-1;q>=0;q--){
 if(!args[q]){fail(4,x);return Bottom;}
 list=types.make(Cons,args[q],list);if(!list){fail(4,x);return Bottom;}}
 if(decl==OptionItem||decl==ResultItem)return decl==OptionItem?types.make(OptionOf,args[0]):types.make(ResultOf,args[0],args[1]);
 return list?types.make(Instance,decl+Named,list):decl+Named;}
 D int field(int ty,int name,int tag){return fieldOf(nominal(ty),name,tag);}
 // A record literal has already resolved its declaration before visiting the fields.
 D int fieldOf(int decl,int name,int tag){
 if(decl>=0){
 Decl&v=d[decl];
 if(v.tag==tag)for(int j=0;j<v.count;j++)if(same(v.fields[j],name)){
 if(tag==Enum&&v.privs>>j&1&&outside(decl))fail(10,name);
 return j;}}
 fail(4,name);return -1;}
 // True when a private field of struct j may not be changed here.
 D bool sealed(int j,U slots){return d[j].privs&slots&&outside(j);}
 // Whether this code is outside the namespace of j. The path of the function that is read counts,
 // not the namespace of its file: a.mk is in namespace a.
 D __noinline__ bool outside(int j){
 Decl&o=d[reads<0?~reads:reads];return (o.owner<0?o.space:d[o.owner].space)!=d[j].space;}
 // True when struct j may not be built or matched here: it is linear or has a priv field. For a priv
 // variant see fieldOf().
 D bool closed(int j){return (d[j].privs||d[j].flags&Linear)&&outside(j);}
 // The slot and type that `.name` or `.0` selects from a record.
 D __noinline__ int select(int ty,int x,int&slot){
 if(types.kind(ty)==TupleOf){
 int want=0;slot=0;
 for(int j=0;j<t[x].len;j++){int v=s[t[x].pos+j]-'0';if(v<0||v>9||want>99){fail(4,x);return Bottom;}want=want*10+v;}
 int q=types.a(ty);while(q&&slot<want){q=types.b(q);slot++;}
 if(!q){fail(4,x);return Bottom;}
 return types.a(q);}
 int decl=nominal(ty);
 slot=fieldOf(decl,x,Struct);if(slot<0)return Bottom;
 return d[decl].generics?instantiate(d[decl].types[slot],ty):d[decl].types[slot];}
 // Type part of a generic declaration as it is in ty.
 D __noinline__ int instantiate(int part,int ty){int args[MaxFields]={};nominal(ty,args);return types.subst(part,args);}
 // Turns the value on the stack into the wanted type. Only an array or a Vec changes, into a slice.
 D void coerce(int want,int ty){
 if(!types.isSlice(want))return;
 if(types.isArray(ty))emit(ViewArray);
 else if(types.kind(ty)==Instance)emit(Field,0); // a Vec holds the header that a slice is
 else if(ty!=want&&under(ty)==Str)emit(RtOp,RtStrWords);}
 // Whether a place of type ty lends its elements where want is wanted.
 D bool lends(int want,int ty){return types.isSlice(want)&&(types.isArray(ty)||types.kind(ty)==Instance);}
 // The same for a mut argument: the address of an array becomes the address of a slice of it.
 D int coercePlace(int want,int ty){
 if(!lends(want,ty))return ty;
 int vec=types.isArray(ty)?0:vecElement(*this,ty);if(!vec&&!types.isArray(ty))return ty;
 int list=types.slice(vec?vec:types.a(ty)),id=bind(-1,list);
 emit(LoadInd);if(vec)emit(Field,0);else emit(ViewArray);emit(Store,id);address(id);return list;}
 // Operations on the elements of an array, slice, or buffer.
 D void at(int list,bool address=false){
 if(types.isArray(list))emit(address?(int)IndexAddr:(int)Index);
 else if(address)emit(ViewAddr);else emit(BufOp,BufGet);}
 D void length(int list){if(types.isSlice(list))emit(BufOp,BufLen);else emit(Length);}
 // Records that a value owns directly. Enum payloads and strings are never written in place.
 D bool record(int ty){
 int k=types.kind(ty);if(k==ArrayOf||k==TupleOf)return true;
 int decl=nominal(ty);return decl>=0&&d[decl].tag==Struct;}
// Whether copying a value takes more than its word. A type parameter knows only at run time.
 D bool whole(int ty){
 if(!param(ty))return record(ty);
 unsigned cp=self->copied|(self->owner>=0&&d[self->owner].tag==Impl?d[self->owner].copied:0u);
 return cp>>(ty-Param)&1;}
// value of a type parameter bound by Copy -> its copy, see copierType.
 D __noinline__ void copyOpen(int ty){
 if(!held(copierType(types,ty))){fail(4,self->name);return;}
 emit(Dup);int plain=emit(Zero);
 emit(CallSlot,2,0);int end=emit(Jump);
 patch(plain);emit(Drop);patch(end);}
// record -> record that shares no writable storage with it. Types may nest deep, so this keeps
// its own stack: next is the coming field, or for an array the Zero that ends its loop.
 D __noinline__ void duplicate(int top){
 int ty[32],next[32],n=0;ty[0]=top;next[0]=-1;
 while(n>=0&&!r->error){
 int q=ty[n],part=0;bool fresh=next[n]<0;
 if(param(q))copyOpen(q);else if(fresh)emit(Copy);
 if(param(q));
 else if(types.isArray(q)){
 if(!fresh){
 int end=next[n],id=h->ir[end-3].a;
 emit(Load,id);emit(Push,0,1);emit('+',U64);emit(Store,id);emit(Jump,end-3);patch(end);live--;}
 else if(whole(types.a(q))){
 part=types.a(q);
 int id=bind(-1,U64);emit(Push);emit(Store,id);
 emit(Load,id);emit(Push,0,types.b(q));emit('<',U64);next[n]=emit(Zero);
 emit(Dup);emit(Load,id);emit(IndexAddr);}
 }else{
 int args[MaxFields]={},decl=nominal(q,args),j=fresh?0:next[n],list=0;
 if(decl<0){list=types.a(q);for(int z=0;z<j;z++)list=types.b(list);}
 for(;!part&&(decl>=0?j<d[decl].count:list>0);j++){
 int z=decl>=0?types.subst(d[decl].types[j],args):types.a(list);if(decl<0)list=types.b(list);
 if(whole(z)){part=z;emit(Dup);emit(FieldAddr,j);}}
 next[n]=j;}
 if(part){
 emit(Dup);emit(LoadInd);
 if(++n==32){fail(8,self->name);return;}
 ty[n]=part;next[n]=-1;
 }else if(n--)emit(StoreInd);}}
 D void owned(int ty,int own){if(own&&whole(ty))duplicate(ty);}
 // A place whose value gets a new owner. Fresh values need no check.
 D void given(int ty,int own){if(own&&!copied(ty))h->owns=1;}
 D int consume(int j,int want,int own=1){owning=own;int ty=lower(j,want);owning=0;return ty;}
 // An untyped literal waits for its type as a union-find node: a of its Push is -1, the type,
 // or another Open. close() fills in the values once every use has been seen.
 D int settle(int ty){
 for(int n=0;loose(ty)&&n<64;n++){int to=h->ir[ty-Open].a;if(to<=0)return ty;ty=to;}
 return ty;}
 enum {Stacked=16}; // refined types on top of each other
 // The type a refined type limits, or ty itself.
 D int under(int ty){
 // Bounded, because types can name each other in a circle. The entry of resolve reports those.
 for(int n=0;n<Stacked&&ty>=Named&&ty<Open&&d[ty-Named].tag==Refined;n++)ty=d[ty-Named].types[0];
 return ty;}
 // Checks the value on the stack, already one of the type below ty, against the rule of ty.
 D __noinline__ void refine(int ty){
 emit(Dup);emit(Invoke,ty-Named,1);emit(Check);}
 // Whether number v of type ty meets the rule at node j of f: 1, 0, or -1 when this cannot tell.
 D __noinline__ int judge(const Function&f,int j,U v,int ty,int level=0){
 Node&q=f.tree[j];int op=q.op;if(level>16)return -1;
 if(op==Not){int a=judge(f,q.a,v,ty,level+1);return a<0?a:!a;}
 if(op==And||op==Or){
 int a=judge(f,q.a,v,ty,level+1),b=judge(f,q.b,v,ty,level+1),ends=op==Or;
 return a==ends||b==ends?ends:a<0||b<0?-1:!ends;}
 if(op!=Eq&&op!=Ne&&op!=Le&&op!=Ge&&op!='<'&&op!='>')return -1;
 U side[2];
 for(int z=0;z<2;z++){
 Node&e=f.tree[z?q.b:q.a];int x=e.pos;bool minus=e.op==Neg;
 if(e.op==Var&&eq(x,"self")){side[z]=v;continue;}
 int at=h->no;
 if(e.op==Var){int c=find(x);if(c<0||d[c].tag!=Const||!plain(c)||d[c].ret!=ty)return -1;constant(c,0);}
 else{if(minus)x=f.tree[e.a].pos;if((minus?f.tree[e.a].op:e.op)!=Literal)return -1;literal(x,ty,minus);}
 side[z]=h->ir[at].val;h->no=at;}
 bool less=isSigned(ty)?(long long)side[0]<(long long)side[1]:side[0]<side[1],same=side[0]==side[1];
 return op==Eq?same:op==Ne?!same:op=='<'?less:op=='>'?!less&&!same:op==Le?less||same:!less;}
 // Turns the number just pushed into one of refined type ty. A rule it breaks is an error.
 D bool admits(int ty,int level=0){
 int j=ty-Named,low=d[j].types[0],fair=-1;
 if(low!=under(low)){if(level>Stacked||!admits(low,level+1))return false;low=under(low);}
 Op v=h->ir[h->no-1];
 if(v.op==Push&&!v.a&&integer(low)){U keep=home;int back=reads;enter(j);fair=judge(f[j],f[j].root,v.val,low);home=keep;reads=back;}
 if(fair<0)refine(ty);
 return fair!=0;}
 // Makes the value on the stack, of type ty, one of type want. A refined value is one of its base
 // type. The other way needs a proof of the rule: exact says that the value is a literal, which
 // is tried here. For a local, agreed() can also use a guarding comparison.
 D bool agree(int&want,int ty,bool exact=false){
 if(want==ty)return true;
 want=settle(want);ty=settle(ty);
 if(want==ty||ty==Bottom)return true;
 int low=under(want),from=under(ty);
 if(low!=want){
 for(int t=ty;t!=from;)if((t=d[t-Named].types[0])==want)return true;
 return exact&&from==ty&&agree(low,ty)&&admits(want);}
 ty=from;if(want==ty)return true;
 if(loose(want)){
 if(!loose(ty)&&!number(ty))return false;
 h->ir[want-Open].a=ty;want=ty;return true;}
 if(loose(ty)){
 if(!number(want))return false;
 h->ir[ty-Open].a=want;return true;}
 return types.accepts(want,ty)||(lends(want,ty)&&vecElement(*this,ty)==types.a(want));}
 D __noinline__ void close(){
 int end=h->no;
 if(proofs){
 // Any assignment or mut borrow invalidates a refinement, even after
 // the use. A let initializer is a Store too, but has no Assign node.
 for(int i=1;i<=h->nn;i++){
 Node&v=node(i);
 if(v.op==Assign&&v.c>0&&h->locals[v.c-1].reg)fail(4,v.pos);}
 for(int j=0;j<end;j++){
 Op&u=h->ir[j];if(u.op==LocalAddr&&h->locals[u.a].reg)fail(4,h->locals[u.a].reg-1);}
 for(int j=0;j<h->nl;j++)h->locals[j].reg=0;}
 for(int j=0;j<end;j++){
 Op&u=h->ir[j];if(u.op==Bytes||u.op==Push||!loose(u.a))continue;
 u.a=settle(u.a);if(loose(u.a))continue; // its literal reports it
 int op=u.op;
 if((op==Neg&&!isSigned(u.a)&&!floating(u.a))||
 ((op=='~'||op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr)&&!integer(u.a)))fail(4,self->name);}
 for(int j=0;j<h->nl;j++)h->locals[j].ty=settle(h->locals[j].ty);
 for(int j=0;j<end;j++){
 Op&u=h->ir[j];if(u.op!=Push||!u.a)continue;
 u.a=settle(Open+j);if(loose(u.a)){fail(4,(int)u.val);return;}}
 for(int j=0;j<end;j++){
 Op u=h->ir[j];if(u.op!=Push||!u.a)continue;
 h->no=j;literal((int)u.val,u.a,u.val>>32);}
 h->no=end;}
 bool opened=false,proofs=false;
 int rules=0; // Rule list with an ensures clause
 // A decimal, hex or binary integer, or a float. Emits exactly one Push.
 D __noinline__ int literal(int x,int want,bool negative=false){
 if(eq(x,W("true"))||eq(x,W("false"))){if(negative)fail(4,x);emit(Push,0,eq(x,W("true")));return Bool;}
 const char*z=s+t[x].pos;int len=t[x].len,j=0,ty=0,radix=10;
 // A character is an integer literal without a suffix.
 bool character=z[0]==39;
 if(len>2&&z[0]=='0'&&(z[1]=='x'||z[1]=='b'||z[1]=='o')){radix=z[1]=='x'?16:z[1]=='b'?2:8;j=2;}
 // The largest n that takes another digit, and the largest digit it takes. No division per digit.
 U most=radix==10?~0ull/10:radix==16?~0ull>>4:radix==8?~0ull>>3:~0ull>>1;int last=radix==10?5:radix-1;
 U n=0;int digits=0,point=0,exponent=0;bool real=false;int lost=0;
 if(character){n=t[x].mate;digits=1;j=len;}
 for(;j<len;j++){
 int c=z[j],v=c>='0'&&c<='9'?c-'0':radix==16&&(c|32)>='a'&&(c|32)<='f'?(c|32)-'a'+10:-1;
 if(c=='_')continue;
 if(c=='.'&&radix==10&&!real){real=true;continue;}
 if(v<0||v>=radix)break;
 digits++;
 // Freeze the prefix once full, even if a later digit would fit.
 if(lost||n>most||(n==most&&v>last)){lost|=v?2:1;if(!real)exponent++;continue;}
 n=n*radix+v;if(real)point++;}
 if(!digits)fail(4,x);
 if(j<len&&radix==10&&(z[j]|32)=='e'){
 int k=j+1,e=0;bool minus=false;real=true;
 if(k<len&&(z[k]=='-'||z[k]=='+'))minus=z[k++]=='-';
 if(k>=len||z[k]<'0'||z[k]>'9')fail(4,x);
 for(;k<len&&((z[k]>='0'&&z[k]<='9')||z[k]=='_');k++)if(z[k]!='_'&&e<100000)e=e*10+z[k]-'0';
 exponent+=minus?-e:e;j=k;}
 if(j<len){ty=scalar(z+j,len-j);if(!number(ty)){fail(4,x);return Bottom;}}
 else ty=want;
 if(j==len&&(!ty||loose(ty))){opened=true;return Open+emit(Push,-1,U(x)|U(negative)<<32);}
 // A bare literal needs a type from its context. An integer never becomes a float.
 if(!number(ty)||(real&&!floating(ty))||(!real&&j==len&&floating(ty))){fail(4,x);return Bottom;}
 if(floating(ty)){
 // Blood rounds an explicit f32 suffix directly, inferred f32 and f16 through f64.
 bool single=ty==F32&&j<len;
 int e=exponent-point;
 U bits=decimalBits(n,e,single);
 if(lost&2)bits=roundTail(bits,e+(n>=10000000000000000000ull?19:18),z,len,single);
 n=ty==F16?doubleToF16(bits):ty==F32&&!single?__float_as_uint(__double2float_rn(__longlong_as_double(bits))):bits;
 if(ty==F16&&n>=0x7c00)fail(4,x);
 if(negative)n|=1ull<<(ty==F16?15:ty==F32?31:63);
 emit(Push,0,n);return ty;}
 int bits=8*widthOf(ty);U top=isSigned(ty)?(1ull<<(bits-1))-!negative:bits==64?~0ull:(1ull<<bits)-1;
 if(lost||n>top||(negative&&!isSigned(ty)))fail(4,x);
 emit(Push,0,negative?0-n:n);return ty;}
 // Whether const j is a single number or bool.
 D bool plain(int j){
 int q=d[j].body;bool minus=k(q)=='-';
 return d[j].end-q==1+minus&&(k(q+minus)=='0'||(!minus&&(eq(q,W("true"))||eq(q,W("false")))));}
 // A number or bool is read in place, anything else from the function that computes it.
 D __noinline__ int constant(int dest,int own){
 Decl&c=d[dest];int q=c.body;bool minus=k(q)=='-';
 if(plain(dest)){
 int ty=literal(q+minus,c.ret,minus);if(ty!=c.ret)fail(4,q);return ty;}
 emit(Invoke,dest);owned(c.ret,own);return c.ret;}
 // The numeric type with this name, or 0.
 D int scalar(const char*z,int len){
 if(len==2&&z[1]=='8')return z[0]=='u'?Byte:z[0]=='i'?I8:0;
 if(len!=3)return 0;
 int v=(z[1]-'0')*10+z[2]-'0';char c=z[0];
 return v==16?c=='u'?U16:c=='i'?I16:0:v==32?c=='u'?U32:c=='i'?I32:c=='f'?F32:0:v==64?c=='u'?U64:c=='i'?I64:c=='f'?F64:0:0;}
 // An integer or float literal without a suffix takes its type from the other operand.
 D bool bare(int j){
 while(node(j).op==Neg)j=node(j).a;
 if(node(j).op!=Literal)return false;
 int x=node(j).pos;const char*z=s+t[x].pos;int len=t[x].len;
 if(z[0]==39)return true;
 if(z[0]<'0'||z[0]>'9')return false;
 if(len>2&&z[1]=='x')return true;
 for(int q=0;q<len;q++)if(z[q]=='u'||z[q]=='i'||z[q]=='f')return false;
 return true;}
 D void show(int ty,int x){
 if(integer(ty))emit(Show,isSigned(ty)?I64:U64);
 else if(floating(ty)&&ty!=F16)emit(Show,ty);
 else if(ty==Bool){
 int no=emit(Zero);emit(Constant,1);int end=emit(Jump);patch(no);emit(Constant,0);patch(end);}
 else if(ty!=Str)fail(4,x);}
 // CStr is the library's single-variant enum Raw { addr: u64 }. Resolve it
 // by its qualified spelling even when the literal has no contextual type.
 D __noinline__ int cString(int x){
 constexpr U space=StdFfiSpace;
 if(names.library())for(int level=0;level<names.levels();level++){
 for(unsigned p=Names::spelled("CStr",4,space);;p++){
 int j=names.at(level,p);if(j<0)break;
 Decl&e=d[j];
 if(e.member||e.space!=space||!eq(e.name,"CStr"))continue;
 if(e.tag!=Enum||e.generics||e.count!=1||e.arity!=1||!eq(e.fields[0],"Raw")||e.params[0]!=U64){
 fail(4,x);return Bottom;}
 emit(Bytes,t[x].pos,CstrData|U(k(x)==Text?t[x].len:0));return Named+j;}}
 fail(5,x);return Bottom;}
 // b"..": an array of its bytes. An empty one takes its type from the slot.
 D __noinline__ int byteString(int x,int want){
 bool some=k(x)==Text;int a=t[x].pos,end=some?a+t[x].len:a,n=0;
 if(!some&&(!types.isSlice(want)||under(types.a(want))!=Byte)){fail(4,x);return Bottom;}
 for(int j=a;j<end;j++,n++)if(s[j]=='\\')j+=s[j+1]=='x'?3:1;
 emit(Bytes,a,U(end-a)|ByteData);emit(RtOp,RtStrWords);
 if(!some)return want;
 emit(FieldAddr,1);return types.array(Byte,n);} // an array record is the tail of a fresh slice: length, words
 // Part: a and b describe a block string, see quoted(). c chains the loads of its $names for own.cuh:
 // 1 + the last one, whose val is 1 + the one before.
 D void part(Node&v){
 v.c=0;
 int x=v.pos,a=t[x].pos,end=a+(k(x)==Text?t[x].len:0),pieces=0;
 if(end>a&&t[x].mate==1){emit(Bytes,a,U(end-a)|RawBytes);return;}
 U indent=v.a?v.a-1:0;
 if(v.b){end--;if(end>a&&s[end-1]=='\r')end--;}
 for(int j=a;indent&&j<end;j++)if(s[j-1]=='\n'){
 int z=j;while(z<end&&z-j<(int)indent&&(s[z]==' '||s[z]=='\t'))z++;
 if(z-j<(int)indent&&z<end&&s[z]!='\n'&&s[z]!='\r'){fail(3,x);return;}}
 indent<<=40;
 for(int j=a;j<end;j++){
 if(s[j]=='\\'){j++;continue;}
 if(s[j]!='$')continue;
 if(j+1<end&&s[j+1]=='$'){j++;continue;}
 int b=j+1,z=b;
 if(b>=end||!(s[b]=='_'||((s[b]|32)>='a'&&(s[b]|32)<='z')))continue;
 if(guard)fail(5,x);
 emit(Bytes,a,U(j-a)|indent);if(pieces++)emit(Cat);
 while(z<end&&((s[z]>='a'&&s[z]<='z')||(s[z]>='A'&&s[z]<='Z')||s[z]=='_'||(s[z]>='0'&&s[z]<='9')))z++;
 int id=-1;
 for(int u=live-1;u>=floor;u--){
 if(h->locals[scope[u]].name<0)continue; // hidden loop bound or service pointer
 Token name=t[h->locals[scope[u]].name];if(name.len!=z-b)continue;
 int l=0;while(l<z-b&&s[name.pos+l]==s[b+l])l++;
 if(l==z-b){id=seek(h->locals[scope[u]].name);break;}}
 int ty=id>=0?settle(h->locals[id].ty):floor?0:state(b,z-b);
 if(!ty){
 U in=home;
 for(;;in=0){
 for(int level=0;level<names.levels()&&!ty;level++)for(unsigned p=Names::spelled(s+b,z-b,in);;p++){
 int j=names.at(level,p);if(j<0)break;
 if(d[j].tag!=Const||d[j].member||d[j].space!=in||t[d[j].name].len!=z-b)continue;
 int l=0;while(l<z-b&&s[t[d[j].name].pos+l]==s[b+l])l++;
 if(l==z-b){ty=constant(j,0);break;}}
 if(ty||!in)break;}}
 if(!ty){fail(10,x);return;}
 if(id>=0){int z=h->no;load(id);if(!r->error){h->ir[z].val=v.c;v.c=z+1;}}
 show(ty,x);emit(Cat);a=z;j=z-1;}
 emit(Bytes,a,U(end-a)|indent);if(pieces)emit(Cat);}
 // Services: lower_service.cuh
 D bool provider(int need);
 D void authority(int need,int x);
 D int state(int pos,int len);
 D int build(int l,int args,int x);
 D __noinline__ int provide(int x,int entries,int body,int want,int own);
 D __noinline__ int provideAll(int x,int entries,int body,int want,int own);
 D void construct();
 D __noinline__ void standard(int s,int level=0);
 // Failures: lower_fail.cuh
 D int errorType(int item){return Named+item;} // IoErrorItem or MalformedItem
 D void label(int decl);
 D int named(int j);
 D bool listed(int row,int ty);
 D void admit(int ty,int x);
 D __noinline__ void unwind(int floor,bool error);
 D __noinline__ void raise(int err);
 D void finish();
 D __noinline__ int defer(Node v);
 D __noinline__ int attempt(int j,int want,int own,int&errors,int&err);
 D void forward(int errors,int err,int x);
 D __noinline__ int propagate(Node v,int want,int own);
 D __noinline__ void wrap(int ty,int x);
 D __noinline__ int failure(Node v);
 D __noinline__ int fallback(Node v,int want,int own);
 D __noinline__ int attemptBlock(Node v,int want,int own);
 D __noinline__ void cover(int arms,int row,int x);
 D __noinline__ int catches(int arms,int slot,int row,int ty,int want,int own,int&end);
 // Leaves the function or closure with the value, or error, on the stack.
 D void leave(bool error=false){
 if(rules&&!thunk&&!error){
 // Every normal way out passes here. The rules themselves have none.
 int list=rules,old=live,id=bind(-1,self->ret);rules=0;
 emit(Store,id);contract(list,id);emit(Load,id);rules=list;live=old;}
 if(thunk)emit(LeaveClosure,thunk->save,error?1:thunk->fallible?2:0);
 else emit(error?(int)RetError:self->fallible?(int)RetOk:(int)Ret);}
 // Only a local, a mut or a move parameter can be written, directly or in part.
 D bool writable(int j){
 for(;;){Node&v=node(j);
 if(v.op==Member||v.op==Index||v.op==Mut||v.op==Move){j=v.a;continue;}
 if(v.op!=Var)return true;
 int id=lookup(v.pos);return id>=self->count||((self->muts|self->moves)>>id&1);}}
 // Emits the address of a place and returns the type stored there.
 D __noinline__ int place(int j){
 Node v=node(j);int x=v.pos,base=pending;
 if(v.op==Mut||v.op==Move)return place(v.a);
 if(v.op==Var){int id=lookup(x);address(id);node(j).b=id+1;return node(j).ty=settle(h->locals[id].ty);}
 if(v.op==Member){
 int slot=0,of=lower(v.a),ty=select(of,x,slot),decl=nominal(of);
 if(decl>=0&&sealed(decl,1ull<<slot))fail(10,x);
 emit(FieldAddr,slot);pending=base;node(j).c=slot+1;return node(j).ty=ty;}
 if(v.op==Index){
 int list=collectionType(*this,lower(v.a)),k=types.kind(list),ty=(k==ArrayOf||k==SliceOf||k==BufOf)?types.a(list):0;if(!ty)fail(4,x);
 lower(v.b,U64);emit(k==ArrayOf?(int)IndexAddr:(int)ViewAddr);pending=base;return ty;}
 // A temporary lives in a hidden local, so writes to it are lost.
 int ty=lower(j),id=bind(-1,ty);emit(Store,id);address(id);pending=base;return ty;}
 // Variables and literals are about half of all nodes. They must not pay for the frame of deep().
 // Nor must a call of a plain function, which most calls are.
 D int lower(int j,int want=0){
 Node&v=node(j);int op=v.op;if(op==Var||op==Literal)return leaf(j,want);
 if(op==Call&&!v.b){int dest=plainTarget(v.pos);if(dest>=0)return plainCall(dest,j,want);}
 return deep(j,want);}
 D __noinline__ int leaf(int j,int want);
 D __noinline__ int leaveLoop(Node&v);
 D __noinline__ int loops(Node&v);
 D __noinline__ int overList(Node&v);
 D __noinline__ int ended(LoopScope&here,int old,int other);
 D __noinline__ void ownPass(int id);
 D __noinline__ int variantOf(Node&v,int want);
 D __noinline__ int slicing(Node&v);
 D __noinline__ int pathMember(int a,int x,int want,int own);
 D __noinline__ int pick(int ty,int x,int own);
 // Only an indexed read can acquire a new value this way. Explicit moves,
 // mutable places and a plain field keep their usual ownership rules.
 D __noinline__ bool indexedCopyType(int ty);
 D __noinline__ void isolateRead(int j,int dest,int later);
 D void indexedArgument(int j,int dest){
 if(node(j).op==Index||node(j).op==Member)isolateRead(j,dest,node(j).next);}
 D __noinline__ int plainCall(int dest,int j,int want);
 D bool local(int name){
 if(spelled&mark(name))for(int j=live-1;j>=floor;j--)if(same(name,h->locals[scope[j]].name))return true;
 return false;}
 // Whether list j of a loop was moved into it, or is a place.
 D bool lasting(int j){
 if(node(j).op==Move)return true;
 while(node(j).op==Member||node(j).op==Index||node(j).op==Range)j=node(j).a;
 return node(j).op==Var;}
 // An argument for a move parameter of type want, a slice. Only a slice will do: a list cannot be
 // lent to a function that keeps it.
 D __noinline__ void handed(int j,int want){
 int got=consume(j,0);if(got!=want&&got!=Bottom)fail(4,node(j).pos);}
 // Whether what only reads may not call f.
 D __noinline__ bool barred(Decl&f){
 bool bad=f.fails||f.needs||f.io;for(int q=0;q<f.count&&!bad;q++)bad=callable(*this,f.types[q]);
 return bad;}
 // The function a bare name calls when nothing about the call has to be inferred, or -1.
 D __noinline__ int plainTarget(int x){
 if(spelled&mark(x))return -1;
 int j=find(x);if(j<0)return -1;
 Decl&f=d[j];return f.tag==Fn&&!f.generics&&!f.bounds&&!f.intrinsic&&!f.forwardRow&&!guard?j:-1;}
 D __noinline__ bool guardedValue(int want,int ty);
 // want after agreeing with ty, or -1. By value, so that callers keep want in a register.
 D __noinline__ int agreed(int want,int ty,bool exact){
 if(!agree(want,ty,exact)){
 if(exact||want<Named||want>=Open||!guardedValue(want,ty))return -1;}
 coerce(want,ty);return want;}
 D __noinline__ int deep(int j,int want);
 D __noinline__ int distant(int x,int want,int own);
 D __forceinline__ int visit(Node&v,int want,int own);
 D __noinline__ int extended(Node v,int want,int own);
 D __noinline__ int build(Node&v,int want);
 D __noinline__ int buildGeneric(Node&v,int want,int j);
 D __forceinline__ int fields(Node&v,int j,int*bound);
 D __noinline__ int wide(Node&v,int j,int*bound);
 D __noinline__ void spread(Node&v,int j,int*bound,int first,U given);
 D __noinline__ U rest(Node&v,int j,int*bound,U slots,int n,unsigned seen);
 D __noinline__ void reorder(U slots,int n){int a[MaxFields];for(int q=0;q<n;q++)a[q]=slots>>4*q&15;arrange(a,n);}
 D __noinline__ int tuple(Node&v,int want);
 D __noinline__ int match(Node v,int want,int own);
 D __noinline__ int call(Node&u,int want);
 D __noinline__ void supply(int dest,int&args,int given);
 D __noinline__ int fetch(int dest,int first,int end);
 D __noinline__ void unbound(int count);
 D __noinline__ int invoke(int dest,int x,int a,int service,int receiver,int explicitArgs,int want,bool handled);
 D __noinline__ int closure(Node v,int params,int ret,bool fallible=false,int errors=0);
 D __noinline__ int functionValue(int dest,int x,int want);
 D __forceinline__ int operation(Node&v,int want);
 // P(x) traps unless the rule holds, P.check(x) gives an Option. 0 when it is another call.
 D __noinline__ int refined(int j,int x,int a,int b){
 int ty=j+Named;
 if(b&&!eq(x,"check"))return 0;
 if(!a||node(a).next){fail(4,x);return Bottom;}
 lower(a,d[j].types[0]);
 if(!b){refine(ty);return ty;}
 if(under(ty)!=d[j].types[0]){fail(5,x);return Bottom;} // the oracle has no check() on a stack of rules
 int old=live,value=bind(-1,ty);emit(Store,value);
 emit(Load,value);emit(Invoke,j,1);int no=emit(Zero);
 emit(Push,0,1);emit(Load,value);emit(Pack,2);int end=emit(Jump);patch(no);
 emit(Push);emit(Pack,1);patch(end);live=old;
 return types.make(OptionOf,ty);}
 // Checked constant integer arithmetic for compile-time const overflow and static requires.
 D static int intBits(int ty){
  switch(ty){case Byte:case Num::I8:return 8;case Num::U16:case Num::I16:return 16;
   case Num::U32:case Num::I32:return 32;case U64:case I64:return 64;default:return 0;}}
 D static bool intSigned(int ty){return ty==Num::I8||ty==Num::I16||ty==Num::I32||ty==I64;}
 D static bool evalBinOp(int op,int ty,U a,U b,U&out){
  if(op==Eq||op==Ne){out=(op==Eq)?(a==b):(a!=b);return true;}
  int w=intBits(ty);if(!w)return false;
  bool sg=intSigned(ty);
  if(sg){
   long long sa=(long long)a,sb=(long long)b;
   long long lo=w==64?(-9223372036854775807LL-1LL):-(1LL<<(w-1));
   long long hi=w==64?9223372036854775807LL:(1LL<<(w-1))-1;
   switch(op){
    case '<':out=sa<sb;return true;case '>':out=sa>sb;return true;
    case Le:out=sa<=sb;return true;case Ge:out=sa>=sb;return true;
    case '+':case '-':case '*':{
     __int128 r=op=='+'?(__int128)sa+sb:op=='-'?(__int128)sa-sb:(__int128)sa*sb;
     if(r<lo||r>hi)return false;out=(U)(long long)r;return true;}
    case '/':case '%':
     if(sb==0||(sa==lo&&sb==-1))return false;
     out=(U)(op=='/'?sa/sb:sa%sb);return true;
    case '&':out=(U)(sa&sb);return true;case '|':out=(U)(sa|sb);return true;case '^':out=(U)(sa^sb);return true;
    default:return false;}
  }else{
   U mask=w==64?~0ull:(1ull<<w)-1;
   switch(op){
    case '<':out=a<b;return true;case '>':out=a>b;return true;
    case Le:out=a<=b;return true;case Ge:out=a>=b;return true;
    case '+':if(a>mask||b>mask-a)return false;out=a+b;return true;
    case '-':if(a<b)return false;out=a-b;return true;
    case '*':if(a&&b>mask/a)return false;out=a*b;return true;
    case '/':case '%':if(!b)return false;out=op=='/'?a/b:a%b;return true;
    case '&':out=a&b;return true;case '|':out=a|b;return true;case '^':out=a^b;return true;
    case Num::Shl:if(b>=(U)w)return false;out=(a<<b)&mask;return true;
    case Num::Shr:if(b>=(U)w)return false;out=a>>b;return true;
    default:return false;}}
 }
 // Evaluates pure constant integer IR in h->ir[0..h->no) using h->pc as a zero-frame scratch stack.
 D void checkConst(int at){
  int sp=0,cap=h->ops/2;if(cap>32)cap=32;
  auto pushU=[&](U v){h->pc[2*sp]=(int)(unsigned)v;h->pc[2*sp+1]=(int)(unsigned)(v>>32);sp++;};
  auto popU=[&](){sp--;return (U)(unsigned)h->pc[2*sp]|((U)(unsigned)h->pc[2*sp+1]<<32);};
  for(int k=0;k<h->no;k++){
   Op u=h->ir[k];
   if(u.op==Push){if(sp>=cap)return;pushU(u.val);}
   else if(u.op==Neg){
    if(sp<1||!intBits(u.a))return;U a=popU(),out=0;
    if(!evalBinOp('-',u.a,0,a,out)){fail(4,at);return;}
    pushU(out);}
   else if(u.op==Not){if(sp<1)return;pushU(!popU());}
   else if(u.op=='+'||u.op=='-'||u.op=='*'||u.op=='/'||u.op=='%'||u.op=='&'||u.op=='|'||u.op=='^'
    ||u.op==Num::Shl||u.op==Num::Shr||u.op==Eq||u.op==Ne||u.op=='<'||u.op=='>'||u.op==Le||u.op==Ge){
    if(sp<2||(!intBits(u.a)&&u.op!=Eq&&u.op!=Ne))return;U b=popU(),a=popU(),out=0;
    if(!evalBinOp(u.op,u.a,a,b,out)){fail(4,at);return;}
    pushU(out);}
   else return;}}
 // Evaluates a simple constant atom (Var param or decimal Literal) from a callee's requires AST.
 D bool reqAtom(Node*ft,int j,Decl&target,Op*argIr,int&ty,U&val){
  Node n=ft[j];
  if(n.op==Var){
   for(int q=0;q<target.count;q++)if(same(target.fields[q],n.pos)){
    ty=under(target.types[q]);val=argIr[q].val;return true;}
   return false;}
  if(n.op==Literal){
   if(eq(n.pos,W("true"))||eq(n.pos,W("false"))){ty=Bool;val=eq(n.pos,W("true"));return true;}
   Token v=t[n.pos];U num=0;int z=0;
   for(;z<v.len;z++){char ch=s[v.pos+z];if(ch=='_')continue;if(ch<'0'||ch>'9')break;
    if(num>(~0ull-(ch-'0'))/10)return false;num=num*10+(ch-'0');}
   if(!z)return false;
   val=num;ty=0;return true;}
  return false;}
 D void checkRequires(int dest,int x,int argBase){
  Decl&target=d[dest];Function&tf=f[dest];
  if(tf.root<=0||tf.tree[tf.root].op!=Contract)return;
  Op*argIr=h->ir+argBase;
  for(int q=0;q<target.count;q++)if(argIr[q].op!=Push)return;
  for(int rq=tf.tree[tf.root].a;rq;rq=tf.tree[rq].next){
   int cond=tf.tree[rq].a;if(!cond)continue;
   Node n=tf.tree[cond];
   if(n.op==Eq||n.op==Ne||n.op=='<'||n.op=='>'||n.op==Le||n.op==Ge){
    int ta=0,tb=0;U va=0,vb=0,out=0;
    if(reqAtom(tf.tree,n.a,target,argIr,ta,va)&&reqAtom(tf.tree,n.b,target,argIr,tb,vb)){
     if(evalBinOp(n.op,ta?ta:tb?tb:(int)U64,va,vb,out)&&!out){fail(4,x);return;}}}}}
 // The rules of a function around its body, or its ensures clauses on the result in local id.
 D __noinline__ void contract(int rules,int id){
 for(int q=rules;q&&!r->error;q=node(q).next){
 Node v=node(q);
 if((id<0)!=(v.a!=0))continue;
 int old=live;guard=true;
 if(id>=0){
 // An ensures sees the parameters and the result, not what the body has declared where it returns. The
 // names of those locals wait in reg, which is 0 until registers are given out.
 for(int j=self->count;j<old;j++){Local&w=h->locals[scope[j]];if(w.name>=0){w.reg=w.name;w.name=-1;}}
 scope[live++]=id;h->locals[id].name=v.pos;spelled|=mark(v.pos);} // names a local without bind()
 lower(v.a?v.a:v.b,Bool);emit(Check,v.a?1:2);pending--;live=old;guard=false;
 if(id>=0)for(int j=self->count;j<old;j++){Local&w=h->locals[scope[j]];if(w.reg){w.name=w.reg;w.reg=0;}}}}
 // Values were evaluated as written. Puts them on the stack as declared.
 D static bool shuffled(U slots,int n){return n&&(slots^0xfedcba9876543210ull)<<(64-4*n);}
 D void arrange(const int*slots,int n){
 int old=live,first=h->nl;for(int q=0;q<n;q++)bind(-1,U64);
 for(int q=n-1;q>=0;q--)emit(Store,first+slots[q]);
 for(int q=0;q<n;q++)emit(Load,first+q);
 live=old;}
 // The payload word of a variant with this field name, or -1.
 D int label(Decl&e,int tag,int name){
 for(int j=0;j<e.width(tag);j++){int z=e.labels[e.types[tag]+j];if(z&&same(z,name))return j;}
 return -1;}
 // The const a pattern names, or -1. Upper case tells it from a binding.
 D int known(Node&v){
 if(v.op!=PatBind||!upper(v.pos))return -1;
 int j=find(v.pos);return j>=0&&d[j].tag==Const?j:-1;}
 // `space.Name { .. }` parses as a variant until its path names a struct.
 D bool record(Node&v){
 if(v.op!=PatVariant||!(v.c&2)||v.b<0)return false;
 int q=v.b;while(k(q-1)=='.'&&k(q-2)=='a')q-=2;
 Cursor c{*this,q};int x,j=c.path(x);
 return j>=0&&d[j].tag==Struct;}
 D bool irrefutable(int j,int level=0){
 Node&v=node(j);if(level>16||known(v)>=0)return false;
 if(v.op==PatWild||v.op==PatBind)return true;
 if(v.op==PatField)return !v.a||irrefutable(v.a,level+1);
 if(v.op!=PatTuple&&v.op!=PatStruct&&!record(v))return false;
 for(int q=v.a;q;q=node(q).next)if(!irrefutable(q,level+1))return false;
 return true;}
 // For a pair of scalars, a preceding arm can constrain the left
 // component, the right, or both. Probe those three keys, never the
 // list of earlier arms. Guards can be shadowed but add no coverage.
 // The table lives only during this walk, before lowering nested arms.
 D __noinline__ void pairArms(int arms){
 int count=0;for(int z=arms;z;z=node(z).next)count++;
 if(count<2)return;
 int slots=1;while(slots<count*2)slots*=2;
 if(slots>(h->ops-2*sizeCacheCap)/2){fail(8,node(arms).pos);return;}
 int*tab=h->pc;
 for(int i=0;i<slots;i++)tab[2*i]=0;
 for(int z=arms;z&&!r->error;z=node(z).next){
 Node&pat=node(node(z).b);
 if(pat.op!=PatTuple||!pat.a)continue;
 int left=pat.a,right=node(left).next;
 if(!right||node(right).next)continue;
 // Positive keys are token indices plus one. -1 means any value.
 auto key=[&](int q){
 Node&v=node(q);
 if(v.op==PatLit&&node(v.a).op==Literal)return v.pos+1;
 return irrefutable(q)?-1:0;};
 int a=key(left),b=key(right);
 unsigned mask=(a>0)+2*(b>0);
 unsigned ha=a>0?Names::hash(*this,a-1):0,hb=b>0?Names::hash(*this,b-1):0;
 for(unsigned m=mask;m;m=(m-1)&mask){
 int x=m&1?a:-1,y=m&2?b:-1;
 unsigned pos=((m&1?ha:0)*2654435761u)^(m&2?hb:0);
 for(int probe=0;;probe++,pos++){
 if(probe==256){fail(8,pat.pos);return;}
 int*slot=tab+2*(pos&(slots-1));
 if(!slot[0]){
 if(m==mask&&a&&b&&!node(z).c){slot[0]=x;slot[1]=y;}
 break;}
 auto equalToken=[&](int i,int j){return i==j||(i>0&&j>0&&same(i-1,j-1));};
 if(equalToken(slot[0],x)&&equalToken(slot[1],y)){fail(4,pat.pos);return;}}}}}
 // Two bits per tuple position, above the low two bits for full
 // coverage. A single boolean test with irrefutable siblings covers
 // that value regardless of the other components of a later arm.
 D __noinline__ U tupleCoverage(int j,U seen){
 int bit=-1;bool whole=true;
 for(int q=node(j).a,i=0;q;q=node(q).next,i++){
 Node&part=node(q);
 if(i<31&&part.op==PatLit&&(eq(part.pos,W("true"))||eq(part.pos,W("false")))){
 int test=2+2*i+eq(part.pos,W("true"));
 if(seen>>test&1)fail(4,part.pos);
 if(bit>=0)whole=false;
 bit=test;}
 else if(!irrefutable(q))whole=false;}
 if(!whole||bit<0)return 0;
 return seen>>(bit^1)&1?3:1ull<<bit;}
 // The tags matched in full by a subpattern. A partial payload is
 // deliberately not evidence for exhaustiveness.
 D __noinline__ U wholeTags(int pat,int ty,U all){
 bool either=node(pat).op==PatOr;U mask=0;
 for(int q=either?node(pat).a:pat;q;q=either?node(q).next:0){
 if(irrefutable(q))return all;
 Node&v=node(q);if(v.op!=PatVariant)return 0;
 for(int z=v.a;z;z=node(z).next)if(!irrefutable(z))return 0;
 int tag=field(ty,v.pos,Enum);if(tag<0)return 0;
 mask|=1ull<<tag;}
 return mask;}
 // Only reached when ordinary tag coverage could not prove a match.
 // A pair of enums forms a matrix. For nested variants each outer tag
 // instead owns a row for one tested payload field. Never combine tests
 // of different fields as though they partitioned the same values.
 // Lowering of all arms is over, so no inner match still needs pc.
 D __noinline__ bool enumCoverage(int arms,int ty){
 bool pair=types.kind(ty)==TupleOf;
 int a=ty,b=0;
 if(pair){
 int q=types.a(ty);if(!q)return false;
 a=types.a(q);q=types.b(q);if(!q||types.b(q))return false;
 b=types.a(q);}
 int first=nominal(a);
 if(first<0||d[first].tag!=Enum)return false;
 int n=d[first].count;if(!n||3*n>h->ops-2*sizeCacheCap)return false;
 U all=members(n),done=0,right=0;
 if(pair){
 int second=nominal(b);if(second<0||d[second].tag!=Enum)return false;
 right=members(d[second].count);if(!right)return false;}
 for(int i=0;i<3*n;i++)h->pc[i]=0;
 for(int arm=arms;arm;arm=node(arm).next){
 Node&v=node(arm);if(done==all)return false;
 if(v.c)continue;
 bool fresh=false,either=node(v.b).op==PatOr;
 for(int p=either?node(v.b).a:v.b;p;p=either?node(p).next:0){
 Node&u=node(p);U rows,mask,need=right;
 if(pair){
 if(u.op!=PatTuple||!u.a||!node(u.a).next)return false;
 rows=wholeTags(u.a,a,all);mask=wholeTags(node(u.a).next,b,right);
 }else{
 if(u.op!=PatVariant)return false;
 int tag=field(a,u.pos,Enum);if(tag<0)return false;
 rows=1ull<<tag;
 int sub=0,slot=0;
 for(int z=u.a,k=0;z;z=node(z).next,k++){
 if(irrefutable(z))continue;
 if(sub)return false;
 bool named=node(z).op==PatField;
 sub=named?node(z).a:z;slot=named?label(d[first],tag,node(z).pos):k;}
 if(!sub){fresh|=!(done&rows);done|=rows;continue;}
 if(slot<0||slot>=d[first].width(tag))return false;
 int&which=h->pc[3*tag];
 if(which&&which!=slot+1)return false;
 which=slot+1;
 int inner=instantiate(d[first].params[d[first].types[tag]+slot],a),decl=nominal(inner);
 if(decl<0||d[decl].tag!=Enum)return false;
 need=members(d[decl].count);mask=wholeTags(sub,inner,need);}
 if(!mask||!rows)return false;
 while(rows){
 int i=__ffsll(rows)-1;rows&=rows-1;
 int*row=h->pc+3*i;
 if(!(done>>i&1))fresh|=(mask&~(U(unsigned(row[1]))|(U(unsigned(row[2]))<<32)))!=0;
 row[1]|=int(mask);row[2]|=int(mask>>32);
 if(unsigned(row[1])==unsigned(need)&&unsigned(row[2])==unsigned(need>>32))done|=1ull<<i;}
 }
 if(!fresh)return false;}
 return done==all;}
 D void equal(int ty,int x){
 if(ty==Str)emit(RtOp,RtStrEq);else if(number(ty)||ty==Bool||loose(ty))emit(Eq,ty);else fail(4,x);}
 // Traits: lower_trait.cuh
 D __noinline__ void alike(int ty,int x,int level=0);
 D __noinline__ void ordering(int ty,int x,int level=0);
 D __noinline__ void dictionary(int trait,int ty,int x,int level=0,int params=0);
 D int ownParams(Decl&o);
 D int supplied(int impl,int sig,int x);
 D bool targetIntrinsic(int x,int ret);
 D int targeted(int j);
 D bool targetDead();
 D void external();
 D void runJob(int x);
 D __noinline__ int sizeC(int ty,int&align,int level=0);
 D __noinline__ void copyC(int record,int memory,int ty,int at,bool back,int x,int rows=0,int stride=0);
 D int handleWord(int ty);
 D void dictionaries(Decl&target,const int*bound,int x,int level=0);
 D bool held(int key);
 D void separate(int ty,int x);
 D bool separable(int ty);
 D void copier(int ty,int x);
 D void apply(int trait,int slot,int ty,int count,int x,int level=0,int params=0);
 D int traitMethod(int ty,int name);
 D __noinline__ int boundReceiver(int name);
 D __noinline__ int traitCall(int sig,int x,int&args,int receiver,int ty,int want,bool handled,int target=0);
 D int name(int x,int ty){
 int id=-1;if(!copied(ty))h->owns=1;
 if(reuse>=0)for(int j=reuse;j<live;j++)if(same(x,h->locals[scope[j]].name))id=scope[j];
 if(id>=0&&h->locals[id].ty!=ty)fail(4,x);
 if(id<0)id=bind(x,ty,Alias);
 emit(Store,id);return id+1;}
 // Matches one component of the record in local id. Its value is loaded only when used.
 D void component(int j,int id,int slot,int ty,int&miss){
 int op=node(j).op;if(op==PatWild)return;
 emit(Load,id);emit(Field,slot);
 if(op==PatBind&&known(node(j))<0){node(j).b=name(node(j).pos,ty);return;}
 int part=bind(-1,ty);emit(Store,part);pattern(j,part,ty,miss);}
 // A pattern need not name every field, with or without `..`.
 // Tests local id and binds names. Failed tests join the miss chain. sure skips the
 // outermost variant test when no other variant is left.
 D __noinline__ void pattern(int j,int id,int ty,int&miss,bool sure=false){
 Node v=node(j);int x=v.pos;
 if(r->error)return;
 if(++depth>200||stackLow(top)){fail(8,x);return;}
 if(record(v)){v.op=node(j).op=PatStruct;v.c=node(j).c=v.c&1;}
 switch(v.op){
 case PatWild:break;
 case PatBind:{
 int value=known(v);emit(Load,id);if(value<0){node(j).b=name(x,ty);break;}
 if(!plain(value)){fail(4,x);break;}
 pending++;int got=constant(value,0);pending--;if(got!=ty)fail(4,x);
 equal(got,x);miss=emit(Zero,miss);break;}
 case PatLit:{
 emit(Load,id);pending++;int got=lower(v.a,ty);pending-=2;
 equal(got,x);miss=emit(Zero,miss);break;}
 case PatOr:{
 int outer=reuse,first=live,ok=-1;
 for(int q=v.a;q&&!r->error;q=node(q).next){
 if(!node(q).next){pattern(q,id,ty,miss);break;}
 int next=-1;pattern(q,id,ty,next);ok=emit(Jump,ok);patchChain(next);if(reuse<0)reuse=first;}
 patchChain(ok);reuse=outer;break;}
 case PatTuple:{
 if(ty==Unit&&!v.a)break;
 if(types.kind(ty)!=TupleOf){fail(4,x);break;}
 int q=v.a,n=0;
 for(int e=types.a(ty);e;e=types.b(e)){if(!q){fail(4,x);break;}component(q,id,n++,types.a(e),miss);q=node(q).next;}
 if(q)fail(4,x);break;}
 case PatStruct:{
 int args[MaxFields]={},decl=nominal(ty,args);U seen=0;
 if(decl<0||d[decl].tag!=Struct||!same(x,d[decl].name)){fail(4,x);break;}
 if(closed(decl)){fail(10,x);break;}
 for(int q=v.a;q&&!r->error;q=node(q).next){
 int slot=field(ty,node(q).pos,Struct);if(slot<0)break;
 if(seen>>slot&1)fail(4,node(q).pos);seen|=1ull<<slot;
 int part=types.subst(d[decl].types[slot],args);
 if(node(q).a)component(node(q).a,id,slot,part,miss);
 else{emit(Load,id);emit(Field,slot);node(q).b=name(node(q).pos,part);}}
 break;}
 case PatVariant:{
 int args[MaxFields]={},decl=nominal(ty,args),tag=field(ty,x,Enum);if(tag<0)break;
 Decl&e=d[decl];
 if(v.b>=0&&!same(v.b,e.name)){fail(4,v.b);break;}
 if(!sure){emit(Load,id);if(e.arity)emit(Field,0);emit(Push,0,tag);emit(Eq,U64);miss=emit(Zero,miss);}
 int n=0,width=e.width(tag);unsigned seen=0;
 for(int q=v.a;q&&!r->error;q=node(q).next){
 int slot=v.c&2?label(e,tag,node(q).pos):n;
 if(slot<0||slot>=width||seen>>slot&1){fail(4,node(q).pos);break;}
 seen|=1u<<slot;n++;
 int part=types.subst(e.params[e.types[tag]+slot],args),sub=v.c&2?node(q).a:q;
 if(sub)component(sub,id,slot+1,part,miss);
 else{emit(Load,id);emit(Field,slot+1);node(q).b=name(node(q).pos,part);}}
 break;}
 default:fail(4,x);}
 depth--;}
 // Plain enums stay immediate. Payload enums have one uniform heap
 // representation, even for variants with no fields: [tag, values...].
 // call: 0 no payload, 1 by position, 2 by field name.
 D int variant(int ty,int name,int args,int call,int want=0){
 int decl=nominal(ty);
 if(decl>=0&&d[decl].generics>2)return payload<MaxFields>(ty,name,args,call,want);
 if(call||decl<0||d[decl].generics||d[decl].tag!=Enum)return payload<2>(ty,name,args,call,want);
 int tag=field(ty,name,Enum);if(tag<0)return Bottom;
 if(d[decl].width(tag))return payload<2>(ty,name,args,call,want); // every field has a default, or it is an error
 emit(Push,0,tag);if(d[decl].arity)emit(Pack,1);return decl+Named;}
 // Max is the most type arguments. These nest, as in .Some(.Some(x)), and Option and Result have two.
 template<int Max>D __noinline__ int payload(int ty,int name,int args,int call,int want){
 int bound[Max]={},decl=nominal(ty,bound);
 int tag=field(ty,name,Enum);if(tag<0)return Bottom;
 Decl&e=d[decl];int count=e.width(tag);
 // Only an unapplied enum name can borrow type arguments from context.
 // An explicit instance keeps its own arguments for the outer type check.
 if(ty<Composite&&want&&nominal(want)==decl)nominal(want,bound);
 // .None {} is .None, and a variant whose fields all have a default needs no braces.
 if(count?call==0&&!e.labels[e.types[tag]]:call==1||args){fail(4,name);return Bottom;}
 emit(Push,0,tag);pending++;
 int n=0;U slots=0;unsigned seen=0; // four bits a slot, as in fields
 for(int z=args;z&&!r->error;z=node(z).next){
 if(n>=count){fail(4,name);return Bottom;}
 int slot=n,value=z;
 if(call==2){
 slot=label(e,tag,node(z).pos);value=node(z).a;
 if(slot<0||seen>>slot&1){fail(4,node(z).pos);return Bottom;}}
 seen|=1u<<slot;slots|=(U)slot<<4*n++;
 argument(value,e.params[e.types[tag]+slot],bound,e.generics);}
 if(call!=1&&e.optional)for(int slot=0;slot<count&&!r->error;slot++){
 int word=e.types[tag]+slot,end=e.types[e.count+word],first=1;
 if(seen>>slot&1||!end)continue;
 for(int q=0;q<word;q++)if(int z=e.types[e.count+q])first=z+1;
 int z=fetch(decl,first,end);if(!z)return Bottom;
 slots|=(U)slot<<4*n++;argument(z,e.params[word],bound,e.generics);}
 if(n!=count){fail(4,name);return Bottom;}
 if(shuffled(slots,n))reorder(slots,n);
 if(e.arity)emit(Pack,n+1);
 if(call==1)refer(decl);
 return instance(decl,bound,name);}
 // True when ty still mentions a type parameter without a binding.
 D __noinline__ bool open(int ty,const int*bound,int level=0){
 if(param(ty))return !bound[ty-Param];
 if(ty<Composite||level>16)return false;
 return open(types.a(ty),bound,level+1)||(types.kind(ty)!=ArrayOf&&types.kind(ty)!=SimdOf&&open(types.b(ty),bound,level+1));}
 // Lowers a value that a declaration with `generics` type parameters receives as
 // type ty, and binds the parameters it determines.
 D void argument(int j,int ty,int*bound,int generics,bool take=true){
 direct=node(j).op==Closure||(direct&&node(j).op==Move);
 if(generics)infer(j,ty,bound,take);else{owning=take;lower(j,ty);owning=0;}}
 D __noinline__ void infer(int j,int ty,int*bound,bool take){
 bool unknown=open(ty,bound);
 if(node(j).op==Closure&&unknown){inferClosure(j,ty,bound);return;}
 int want=unknown?0:types.subst(ty,bound);
 int got=take?consume(j,want):lower(j,want);
 if(unknown){
 int elem=lends(ty,got)?vecElement(*this,got):0;
 if(elem?!types.unify(types.a(ty),elem,bound):!types.unify(ty,got,bound))fail(4,node(j).pos);if(node(j).op==Mut)coercePlace(ty,got);else coerce(ty,got);}}
 D __noinline__ void inferClosure(int j,int ty,int*bound){
 int kind=types.kind(ty),fn=kind==Failing?types.a(ty):ty;
 if(types.kind(fn)!=FnOf||open(types.a(fn),bound)){fail(4,node(j).pos);return;}
 int base=pending,got=closure(node(j),types.subst(types.a(fn),bound),0,kind==Failing,kind==Failing?types.b(ty):0);
 pending=base+1;
 if(!types.unify(types.b(fn),got,bound))fail(4,node(j).pos);}
};
#include "lower_refined.cuh"
D __noinline__ int Lower::leaveLoop(Node&v){
 int x=v.pos,a=v.a,op=v.op;
 if(!loop){fail(3,x);return Bottom;}
 if(a){
 // Values are evaluated before the operands below them are discarded.
 int n=0,top=pending;
 if(op==Break){
 int ty=consume(a,loop->ty);if(!loop->ty)loop->ty=ty;
 if(loop->result<0){
 // Statement loops allow a unit expression. Evaluate its effects before unwind.
 if(ty!=Unit&&ty!=Bottom)fail(3,x);
 emit(Drop);
 }else emit(Store,loop->result);}
 else{
 for(int z=a;z&&!r->error;z=node(z).next)consume(z,n<loop->states?h->locals[loop->state+n].ty:0),n++;
 if(n!=loop->states){fail(3,x);return Bottom;}
 while(n--)emit(Store,loop->state+n);}
 pending=top;}
 else if(op==Break?loop->result>=0&&loop->ty&&loop->ty!=Unit:loop->states>0)fail(3,x);
 else if(op==Break&&loop->result>=0)loop->ty=Unit;
 unwind(loop->live,false);
 for(int n=loop->base;n<pending;n++)emit(Drop);
 int&link=op==Break?loop->exits:loop->continues;
 link=emit(Jump,link);return Bottom;}
// The variable of one pass of a loop whose body writes it. It takes the place of the counter, local id, in
// the scope.
D __noinline__ void Lower::ownPass(int id){
 if(r->error)return;
 Local v=h->locals[id];live--;int own=bind(v.name,v.ty);emit(Load,id);emit(Store,own);}
D __noinline__ int Lower::loops(Node&v){
 // c is negative if the body writes the variable: one more value kept over the calls would cost nesting depth.
 int x=v.pos,a=v.a,b=v.b,op=v.op,c=op==For&&v.ty?-v.c:v.c,other=orElse;orElse=0;
 LoopScope scopeHere{-1,-1,pending,live};LoopScope*outer=loop;
 int old=live,id=0,limit=0;
 if(other){scopeHere.result=hidden(U64);scopeHere.ty=orWant;}
 int over=U64;
 if(op==For){
 int end=node(b).op==Upto?node(b).a:b;
 if(bare(a)&&!bare(end)){ // the end decides the type of the start
 over=lower(b);if(!integer(over))fail(4,x);
 lower(a,over);limit=hidden(over);id=bind(x,over);emit(Store,id);emit(Store,limit);} // a literal has no effects
 else{
 over=lower(a,bare(a)?U64:0);if(!integer(over))fail(4,x);
 lower(b,over);limit=hidden(over);id=bind(x,over);emit(Store,limit);emit(Store,id);}}
 int mark=heapMark(),start=h->no;
 if(op==For){emit(Load,id);emit(Load,limit);emit('<',over);}else lower(a,Bool);
 int z=emit(Zero,0,op==While?a:0);pending=scopeHere.base;loop=&scopeHere;
 if(c<0){c=-c;ownPass(id);}
 lower(op==For?c:b,Bottom);emit(Drop);loop=outer;
 patchChain(scopeHere.continues);
 if(op==For){emit(Load,id);emit(Push,0,1);emit('+',over);emit(Store,id);}
 repeat(start,mark);patch(z);return ended(scopeHere,old,other);}
// The end of a for loop, where only the exit without a break arrives. other is its else block.
D __noinline__ int Lower::ended(LoopScope&here,int old,int other){
 if(!other){patchChain(here.exits);emit(Push);live=old;return Unit;}
 live=old;pending=here.base;owning=1; // it sees no name of the loop
 int ty=lower(other,here.ty);
 if(ty!=Bottom){
 if(here.ty&&!agree(here.ty,ty))fail(4,node(other).pos);
 if(!here.ty)here.ty=ty;
 emit(Store,here.result);}
 patchChain(here.exits);live=old;
 if(ty==Bottom&&here.exits<0){emit(Push);return Bottom;}
 if(here.ty&&here.ty!=Unit)emit(Load,here.result);else emit(Push);
 return here.ty?here.ty:Unit;}
D __noinline__ int Lower::variantOf(Node&v,int want){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 int from=want;
 if(c)from=node(c).op==TypeName?node(c).a:Named+head(c);
 if(nominal(from)<0||d[nominal(from)].tag!=Enum){fail(4,x);return Bottom;}
 return variant(from,x,a,b,want);}
D __noinline__ int Lower::slicing(Node&v){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 int src=lower(a);
 if(under(src)==Str){
  int old=live,xs=bind(-1,Str);emit(Store,xs);emit(Load,xs);
  if(b)lower(b,U64);else{emit(Push);pending++;}
  if(c)lower(c,U64);else{emit(Load,xs);emit(Length);}
  emit(RtOp,RtStrSlice);live=old;return Str;}
 int list=collectionType(*this,src),ty=types.elem(list),old=live;if(!ty)fail(4,x);
 coerce(types.slice(ty),list);list=types.slice(ty);
 int xs=bind(-1,list);emit(Store,xs);emit(Load,xs);
 if(b)lower(b,U64);else {emit(Push);pending++;}
 if(c)lower(c,U64);else{emit(Load,xs);emit(BufOp,BufLen);}
 emit(BufOp,BufSlice);live=old;return list;}
D __noinline__ int Lower::pathMember(int a,int x,int want,int own){
 if(node(a).op==TypeName)return variant(node(a).a,x,0,0,want);
 int j=node(a).op==Var||node(a).op==Member?head(a):-1;
 if(j>=0){int k=method(j,x);if(k>=0&&d[k].tag==Const)return constant(k,own);}
 if(j>=0&&d[j].tag==Enum)return variant(j+Named,x,0,false,want);
 if(j==-1&&(node(a).op==Var||node(a).op==Member)){
 Path q;if(dotted(a,q)){int k=q.find(*this,x);if(k>=0&&d[k].tag==Const)return constant(k,own);}}
 return 0;}
// Reads member x of the value of type ty on the stack.
D __noinline__ int Lower::pick(int ty,int x,int own){
 int slot=0;
 if((ty==Str||types.elem(ty))&&eq(x,"len")){length(ty);return U64;}
 ty=select(ty,x,slot);emit(Field,slot);owned(ty,own);given(ty,own);refer(slot);return ty;}
// Replace this bounded walk with Lower::copyable and setCopy when slice
// copying lands. Visit each distinct type once, including immutable payloads. Walking the
// expanded tree would double the work at each level of a pair of pairs.
D __noinline__ bool Lower::indexedCopyType(int ty){
 int work[32],n=0;
 auto add=[&](int q){
 if(q<Named)return param(q)?whole(q):scalarType(q);
 for(int i=0;i<n;i++)if(work[i]==q)return true;
 if(n==32){fail(8,self->name);return false;}
 work[n++]=q;return true;};
 if(!add(ty))return false;
 for(int i=0;i<n;i++){
 int q=work[i],k=types.kind(q);
 if(k==SimdOf)continue;
 if(k==ResultOf||k==OptionOf||k==ArrayOf){
 if(!add(types.a(q))||(k==ResultOf&&!add(types.b(q))))return false;
 continue;}
 if(k==TupleOf){
 for(int t=types.a(q);t;t=types.b(t))if(!add(types.a(t)))return false;
 continue;}
 int decl=nominal(q);
 if(decl<0||!(d[decl].flags&Copied)||d[decl].flags&Linear||d[decl].views)return false;
 bool variant=d[decl].tag==Enum;
 if(!variant&&d[decl].tag!=Struct)return false;
 for(int j=0;j<(variant?d[decl].arity:d[decl].count);j++){
 int field=variant?d[decl].params[j]:d[decl].types[j];
 if(!add(k==Instance?instantiate(field,q):field))return false;}}
 return true;}
// The argument is still on top of the stack. Save it before a later
// expression or a borrowed writer can change its source. dest is a
// declaration, -1 for a service, -2 for comparison, or a negated FnOf.
// A function value by itself cannot capture a mutable alias of the list:
// the caller would have to lend it twice.
D __noinline__ void Lower::isolateRead(int j,int dest,int later){
 if(r->error)return;
 // Plain and function-value calls have already coerced the node to
 // the formal type. Receivers and inference check slice formals at the
 // call site, since their node can still carry the source array type.
 int ty=node(j).ty;
 while(node(j).op==Member)j=node(j).a;
 if(node(j).op!=Index||!whole(ty))return;
 if(dest!=-1&&(dest<0||!d[dest].muts)){
 bool possible=false;
 auto callback=[&](int arg){
 int kind=types.kind(arg);
 return param(arg)||kind==FnOf||kind==Failing;};
 if(dest<=-Composite){
 for(int list=types.a(-dest);list;list=types.b(list))
 if(types.kind(list)==ConsMut||callback(types.a(list))){possible=true;break;}}
 for(int i=0;dest>=0&&i<d[dest].count;i++){
 int arg=d[dest].types[i];
 if(arg==SelfType&&d[dest].owner>=0&&d[d[dest].owner].tag==Trait)continue;
 if(callback(arg)){possible=true;break;}}
 // A simple operator is harmless both as an argument and as the
 // subscript in a later argument, e.g. cmp(v[j], v[j-gap]).
 auto simple=[&](int z){
 int op=node(z).op;
 if(op==Var||op==Literal||op==Empty)return true;
 if(op=='+'||op=='-'||op=='*'||op=='/'||op=='%'||op=='&'||op=='|'||op=='^'||
 op==Num::Shl||op==Num::Shr||op==Eq||op==Ne||op==Le||op==Ge||op=='<'||op=='>'){
 int left=node(node(z).a).op,right=node(node(z).b).op;
 return (left==Var||left==Literal)&&(right==Var||right==Literal);}
 return false;};
 for(int q=later;q&&!possible;q=node(q).next){
 int z=q;
 while(node(z).op==Member||node(z).op==Index){
 if(node(z).op==Index&&!simple(node(z).b)){possible=true;break;}
 z=node(z).a;}
 possible=possible||!simple(z);}
 if(!possible)return;}
 if(indexedCopyType(ty))duplicate(ty);}
D __noinline__ int Lower::plainCall(int dest,int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);int x=v.pos,base=pending,n=0;
 if(++depth>200||stackLow(top)){fail(8,x);return Bottom;}
 bool handled=accept;accept=false;owning=0;
 want=want==Bottom?0:want?settle(want):0;
 Decl&f=d[dest];if(f.optional)supply(dest,v.a,0);
 if(f.io&~self->io||(f.fails&&!handled))fail(9,x);
 int argBase=h->no;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 if(n>=f.count){fail(4,x);break;}
 int op=node(z).op;bool mut=f.muts>>n&1;if(mut)h->owns=1;
 if(mut!=(op==Mut)||(op==Move&&!(f.moves>>n&1)))fail(4,node(z).pos);
 direct=op==Closure||op==Move;owning=f.moves>>n&1;if(owning&&types.isSlice(f.types[n]))handed(z,f.types[n]);else lower(z,f.types[n]);
 if(!(f.moves>>n&1))indexedArgument(z,dest);
 n++;owning=0;}
 if(n!=f.count)fail(4,x);
 if(f.rules&&!r->error&&f.count>0&&h->no==argBase+f.count)checkRequires(dest,x,argBase);
 for(int q=0;q<f.needs;q++)authority(f.need[q],x);
 emit(Invoke,dest,n+f.needs);if(f.fallible)emit(PushError);
 raised=f.fails;if(linear(f.ret)||f.views>>ViewHeld)h->owns=1;
 int ty=settle(f.ret);depth--;direct=false;pending=base+1;v.c=dest+1;
 if(want&&want!=ty){want=agreed(want,ty,false);if(want<0)fail(4,x);else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
D __noinline__ int Lower::leaf(int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);direct=false;bool number=v.op==Literal;int x=v.pos;
 if(depth>=200||stackLow(top)){fail(8,x);return Bottom;}
 int base=pending,own=max(owning,0),ty;owning=0;
 want=want==Bottom?0:want?settle(want):0;
 if(number)ty=literal(x,loose(want)?0:under(want));
 else{
 int id=seek(x);
 if(id<0)ty=distant(x,loose(want)?0:want,own);
 else{
 load(id);v.b=id+1;Local&l=h->locals[id];ty=settle(l.ty);given(ty,own);
 if(own==1||l.ref||l.weight<0)owned(ty,own);}} // a dying local gives its record away
 ty=settle(ty);pending=base+1;
 if(want&&want!=ty){
 if(!number&&lends(want,ty)){v.c|=Viewed;h->owns=1;}
 want=agreed(want,ty,number);if(want<0)fail(4,x);else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
// A name that is no local: a function, layer parameter or constant.
D __noinline__ int Lower::distant(int x,int want,int own){
 int dest=find(x);if(dest>=0&&d[dest].tag==Fn&&d[dest].owner<0)return functionValue(dest,x,want);
 int ty=state(t[x].pos,t[x].len);if(!ty&&dest>=0&&d[dest].tag==Const)return constant(dest,own);
 if(!ty)fail(10,x);else owned(ty,own);return ty?ty:(int)Bottom;}
D __noinline__ int Lower::deep(int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);bool argument=direct;direct=false;
 if(++depth>200||stackLow(top)){fail(8,v.pos);return Bottom;}
 // Every expression leaves one operand on fallthrough. A loop exit
 // must discard any partially evaluated call, binary or aggregate.
 int base=pending,own=max(owning,0);owning=0;
 // A want of Bottom means nobody uses the value. The branches of v may then differ in type.
 if(want==Bottom){if(v.op!=If&&v.op!=Match&&v.op!=Block)want=0;}
 else if(want)want=settle(want);
 int ty=settle(visit(v,loose(want)?0:v.op==Neg?under(want):want,own));depth--;
 if(v.op==Closure&&!argument&&captures)fail(4,v.pos);pending=base+1;
 // Moving a number does something, except as an argument.
 if(v.op==Move&&!(argument&&node(v.a).op==Var&&scalarType(ty)))h->owns=1;
 if(owning<0){if(v.op==Member||v.op==Call)v.c=-owning;owning=0;}
 if(want&&want!=Bottom&&want!=ty){
 if((v.op==Member||v.op==Index)&&lends(want,ty)){v.c|=Viewed;h->owns=1;}
 want=agreed(want,ty,v.op==Neg&&node(v.a).op==Literal);if(want<0)fail(4,v.pos);else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
D __forceinline__ int Lower::visit(Node&v,int want,int own){
 // Read again after a recursive call: a copy would lie on the stack of every level.
 int&x=v.pos,&a=v.a,&b=v.b,&c=v.c,&op=v.op;
 switch(op){
 case Empty:emit(Push);return Unit;
 case Part:{
 int form=k(x)==Text?t[x].mate:s[t[x].pos]=='b'?2:s[t[x].pos]=='c'?3:0;
 if(form==2)return byteString(x,want);
 if(form==3)return cString(x);
 part(v);return Str;}
 case Show:show(lower(a),x);return Str;
 case Cat:lower(a,Str);lower(b,Str);emit(Cat);return Str;
 case Block:{
 int old=live,ty=Unit;if(!a)emit(Push);
 for(int z=a;z&&!r->error;z=node(z).next){
 int names=live,kind=node(z).op;bool last=!node(z).next;
 if(last)owning=own;
 ty=lower(z,last?want:(int)Bottom);if(!last){
 // These two end with a Push of unit, and no jump leads behind it.
 if(kind==Let||kind==Assign)h->no--;else emit(Drop);
 pending--;}
 // `is` binds names only within its own statement.
 if(kind!=Let&&kind!=LetPat&&kind!=Defer)live=names;}
 if(ty!=Bottom)unwind(old,false);
 live=old;return ty;}
 case Let:{
 int names=live,ty=consume(a,b);live=names;
 int id=bind(x,b?b:ty);v.c=id+1;emit(Store,id);emit(Push);return Unit;}
 case Assign:{
 int id=lookup(x);if(id<self->count&&!((self->muts|self->moves)>>id&1))fail(4,x);
 bool ref=h->locals[id].ref==ByAddress;if(ref){emit(Load,id);pending++;}
 consume(a,h->locals[id].ty);if(ref)emit(StoreInd,h->locals[id].ty);else emit(Store,id);
 v.c=id+1;emit(Push);return Unit;}
 case Move:owning=1;return lower(a,want);
 case Return:consume(a,thunk?thunk->ret:self->ret,2);finish();return Bottom;
 case If:{
 if(keeps())if(int q=targeted(a);q>=0){owning=own;return lower(q?b:c,want);}
 int names=live;
 lower(a,Bool);int z=emit(Zero,0,a);pending--;owning=own;
 // Both unpatched edges carry the condition for targetDead().
 int ty=lower(b,want);int end=emit(Jump,0,a);patch(z);pending--;
 live=names;owning=own;
 int other=lower(c,ty==Bottom||want==Bottom?want:ty);patch(end);
 if(want==Bottom)return ty==Bottom&&other==Bottom?Bottom:Unit;
 return ty==Bottom?other:ty;}
 case Match:return match(v,want,own);
 case Break:case Continue:return leaveLoop(v);
 case While:case For:return loops(v);
 case ForIn:return overList(v);
 case ForElse:{
 // The loop takes both of these before it lowers anything else.
 h->owns=1;orElse=b;orWant=want;Node&u=node(a);
 int ty=u.op==For?loops(u):overList(u);u.ty=Unit;return ty;} // loops reads the type the parser left
 case Variant:return variantOf(v,want);
 case Range:if(own)h->owns=1;return slicing(v);
 case Member:{
 int root=a;while(node(root).op==Member)root=node(root).a;
 // A path to a constant or variant never starts with a local.
 if(node(root).op==TypeName||(node(root).op==Var&&!local(node(root).pos))){int ty=pathMember(a,x,want,own);if(ty)return ty;}
 return pick(under(lower(a)),x,own);}
 case Provide:return provide(x,a,b,want,own);
 case Fail:return failure(v);
 case Propagate:return propagate(v,want,own);
 case Default:return fallback(v,want,own);
 case Try:return attemptBlock(v,want,own);
 case Defer:return defer(v);
 case Call:case CallOf:return call(v,want);
 case Vector:{
 if(int elem=types.kind(want)==Instance?vecElement(*this,want):!a&&types.isSlice(want)?-1:0)return vecLiteral(*this,a,want,elem);
 int ty=types.elem(want),n=0;
 for(int z=a;z&&!r->error;z=node(z).next){ty=consume(z,ty);n++;}
 int result=types.array(ty,n);if(!result||(!n&&!types.isArray(want)))fail(4,x);emit(Pack,n);return result;}
 case Index:{
 int list=collectionType(*this,lower(a)),ty=types.kind(list)==BufOf?types.a(list):types.elem(list);if(!ty)fail(4,x);lower(b,U64);at(list);owned(ty,own);given(ty,own);return ty;}
 case Not:lower(a,Bool);emit(Not);return Bool;
 case And:case Or:{
 lower(a,Bool);if(op==Or)emit(Not);int z=emit(Zero);pending--;lower(b,Bool);int end=emit(Jump);patch(z);emit(Push,0,op==Or);patch(end);return Bool;}
 case Build:return build(v,want);
 case Tuple:return tuple(v,want);
 case Upto:case Typed:case Assert:case Repeat:case Span:case Is:case LetPat:case Set:case Loop:case Gather:case Grow:case Closure:case Mut:case Elsewhere:case Quote:
 return extended(v,want,own);
 default:return operation(v,want);
 }}
#include "lower_simd.cuh"
template<class L> D __noinline__ int projectComparison(L&,int,int,int,int,int&);
D __noinline__ void unorderedValue(Lower&,int,int,int);
// Unlike explicit Ord.cmp, relational operators return false on an
// unordered operand. Preserve the evaluated values across both calls.
D __noinline__ void relational(Lower&l,int ty,int x,int op){
 int old=l.live,skip=-1,level=0;
 if(ty>=Named)ty=projectComparison(l,ty,x,OrdTrait,DeriveOrd,level);
 if(l.r->error)return;
 if(!integer(ty)&&ty!=Str&&ty!=Bool&&ty!=Unit){
   int right=l.bind(-1,ty),left=l.bind(-1,ty);
   l.emit(Store,right);l.emit(Store,left);
   for(int j=0;j<2;j++){
     l.emit(Load,j?right:left);unorderedValue(l,ty,x,level);
     l.emit(Not);skip=l.emit(Zero,skip);
   }
   l.emit(Load,left);l.emit(Load,right);l.live=old;
 }
 l.ordering(ty,x,level);l.emit(Push,0,op=='<'||op==Ge?0:2);
 l.emit(op=='<'||op=='>'?(int)Eq:(int)Ne,U64);
 if(skip>=0){
   int end=l.emit(Jump);l.patchChain(skip);l.emit(Push);l.patch(end);
 }
}
// Arithmetic, bitwise operations and comparisons, with one or two operands.
D __forceinline__ int Lower::operation(Node&v,int want){
 int&x=v.pos,&a=v.a,&op=v.op;
 if(op==Neg){
 if(node(a).op==Literal)return literal(node(a).pos,want,true);
 int ty=under(lower(a,want));
 if(types.kind(ty)==SimdOf)return simdOperation(*this,Neg,ty,0,x);
 if(!isSigned(ty)&&!floating(ty)&&!loose(ty))fail(4,x);arithmetic(Neg,ty);return ty;}
 if(op=='~'){int ty=under(lower(a,want));if(!integer(ty))fail(4,x);emit('~',ty);return ty;}
 bool cmp=op==Eq||op==Ne||op==Le||op==Ge||op=='<'||op=='>';
 want=under(want);int hint=cmp||!number(want)?0:want,ty;
 if(!hint&&bare(a)&&!bare(v.b)){
 // Reserve the left operand until the right one has given it a type.
 int j=emit(Push);pending++;ty=under(lower(v.b));int end=h->no;h->no=j;lower(a,ty);h->no=end;}
 else{ty=under(lower(a,hint));if(types.kind(ty)==SimdOf)return simdOperation(*this,op,ty,v.b,x);
 if(cmp&&(node(a).op==Index||node(a).op==Member))isolateRead(a,-2,v.b);
 lower(v.b,ty);}
 ty=under(settle(ty));
 bool bits=op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr;
 if(op==Eq||op==Ne){alike(ty,x);if(op==Ne)emit(Not);return Bool;}
 if(cmp&&!number(ty)&&!loose(ty)){
 relational(*this,ty,x,op);return Bool;}
 if(!loose(ty)&&(bits?!integer(ty):!number(ty)))fail(4,x);
 arithmetic(op,ty);return cmp?Bool:ty;}
#include "lower_numeric.cuh"
#include "lower_intrinsic.cuh"
#include "lower_str.cuh"
#include "lower_clone.cuh"
#include "lower_sys.cuh"
#include "lower_target.cuh"
#include "lower_extern.cuh"
#include "lower_quote.cuh"
// Copies nodes first to end of the defaults of declaration dest, see checkDefaults. Their links move
// by shift. Returns the last one, or 0.
D __noinline__ int Lower::fetch(int dest,int first,int end){
 Function&from=f[dest];int shift=h->nn+1-first,z=end+shift;
 if(z>=h->nodes){fail(8,self->name);return 0;}
 for(int q=first;q<=end;q++){
 Node&v=h->tree[++h->nn];v=from.tree[from.nodes-1+q];int op=v.op;
 if(v.next)v.next+=shift;
 // Type arguments are Empty nodes whose a is a type. A direct call
 // encodes the first such node as -1-index; a receiver uses next.
 if(v.a&&op!=Part&&op!=TypeName&&op!=Empty)v.a+=shift;
 if(op==Call&&v.b<-1)v.b-=shift;
 if(v.b>0&&(op==Call||op==Build))v.b+=shift;
 if(v.c>0&&op==Variant)v.c+=shift;}
 return z;}
// Appends the defaults of parameters that a call leaves out to its arguments. given: 1 with a receiver.
D __noinline__ void Lower::supply(int dest,int&args,int given){
 Decl&f=d[dest];int n=given,last=0,before=0;
 for(int z=args;z;z=node(z).next){before=last;last=z;n++;}
 int missing=f.count-n;if(missing<=0||floor)return; // a call in a default gives all arguments
 // A closure for the last parameter is written last, whatever was left out before it.
 int tail=0;
 if(!(f.optional>>(f.count-1)&1)){if(n==given)return;tail=last;last=before;n--;}
 for(int j=n;j<n+missing&&!r->error;j++){
 if(!(f.optional>>j&1))break; // too few arguments, which the caller reports
 int first=1,end=-f.params[j];if(end<=0)break; // a library item that failed
 for(int q=0;q<j;q++)if(f.optional>>q&1)first=1-f.params[q];
 int z=fetch(dest,first,end);if(!z)return;
 if(last)node(last).next=z;else args=z;
 last=z;}
 if(tail){if(last)node(last).next=tail;else args=tail;}}
D __noinline__ int Lower::call(Node&u,int want){
 Node v=u;int x=v.pos,a=v.a,b=v.b;int&args=v.op==CallOf?u.b:u.a;
 bool handled=accept;accept=false;if(!want&&handled)want=expected;
 if(b==-1&&guard)fail(5,x);
 if(b==-1)return sysMethod(*this,v.c,x,a,handled);
 int explicitArgs=b<-1?-1-b:v.op==Call&&b>0?node(b).next:0;
 if(b>0&&!a&&!explicitArgs&&t[x].len>4&&t[x].len<7){
 const char*z=s+t[x].pos;
 int to=z[0]=='t'&&z[1]=='o'&&z[2]=='_'?scalar(z+3,t[x].len-3):0;
 if(to){int from=under(lower(b));if(!number(from))fail(4,x);if(guard&&(floating(from)||floating(to)))fail(5,x);if(from!=to)emit(Convert,from,to);return to;}}
 int callee=-1;
 if(v.op==CallOf){int ty=consume(a,0);a=b;b=0;callee=bind(-1,ty);emit(Store,callee);pending--;}
 if(!b){
 int id=callee<0?seek(x):callee,ty=id<0?0:h->locals[id].ty,kind=types.kind(ty),fn=kind==Failing?types.a(ty):ty;
 if(id>=0){
 if(guard)fail(5,x);
 if(types.kind(fn)!=FnOf||kind==Failing&&!handled){fail(4,x);return Bottom;}
 int n=1,q=types.a(fn);
 for(int z=a;z&&!r->error;z=node(z).next){
 if(!q){fail(4,x);return Bottom;}
 bool mut=types.kind(q)==ConsMut;
 if(mut!=(node(z).op==Mut))fail(4,node(z).pos);
 lower(z,types.a(q));if(types.kind(q)!=ConsMove)indexedArgument(z,-fn);
 q=types.b(q);n++;}
 if(q)fail(4,x);
 load(id);emit(CallSlot,n,0);
 if(kind==Failing){emit(PushError);raised=types.b(ty);}
 return types.b(fn);}}
 if(b<0)b=0;
 // Before the dot: a service, a type, or the value a method works on.
 int dest=b?head(b):find(x),service=dest,receiver=0;
 if(b&&dest>=0&&d[dest].tag==Const)dest=-2; // a method of its value
 if(!b&&dest>=0&&d[dest].tag==Const){fail(5,x);return Bottom;}
 if(explicitArgs&&dest>=0&&d[dest].tag==Refined){fail(4,x);return Bottom;}
 if(dest>=0&&d[dest].tag==Refined){
 int made=refined(dest,x,a,b);if(made)return made;}
 // T.method(args) chooses the dictionary for T without passing T as a value.
 if(b&&dest==-1&&node(b).op==Var&&self->generics){
 int ty=boundReceiver(node(b).pos);
 if(ty){
 int sig=traitMethod(ty,x);
 if(sig<0||explicitArgs){fail(sig==-1?10:4,x);return Bottom;}
 return traitCall(sig,x,args,0,0,want,handled,ty);}}
 if(b&&dest==-1){dest=pathCall(b,x);if(dest==-1){fail(10,node(b).pos);return Bottom;}
 if(dest>=0){b=0;
 if(d[dest].tag==Refined){if(explicitArgs){fail(4,x);return Bottom;}return refined(dest,x,a,0);}}}
 if(b&&dest>=0){
 if(d[dest].tag==Trait){
 // The one type argument in Trait.f<T>() is Self.
 if(explicitArgs&&(explicitArgs<0||node(explicitArgs).next)){fail(4,x);return Bottom;}
 int sig=::operation(*this,dest,x);if(sig<0){fail(10,x);return Bottom;}
 return traitCall(sig,x,args,0,0,want,handled,explicitArgs?node(explicitArgs).a:0);}
 if(d[dest].tag==Service){
 // A plain function may be declared in the namespace of a service.
 int op=::operation(*this,dest,x);if(op<0){op=method(dest,x);b=0;}
 dest=op;}
 else{
 int f=method(dest,x);
 if(f<0&&d[dest].tag==Enum)return variant(explicitArgs?applied(dest,explicitArgs,x):node(b).op==TypeName?node(b).a:dest+Named,x,a,1,want);
 // In T<A>.f(x), A are the type arguments of f, and all of them. They come as a list of types.
 if(int args=node(b).op==TypeName?applied(node(b).a):0){if(explicitArgs)fail(5,x);explicitArgs=-args;}
 dest=f;b=0;}}
 else if(b){
 int start=h->no,base=pending,names=live;receiver=lower(b);
 // Ord for str delegates to the inherent cmp method. Resolving the trait
 // first would call Ord.cmp recursively instead of comparing the bytes.
 if(receiver==Str&&!explicitArgs&&eq(x,"cmp")){
 if(!a||node(a).next||node(a).op==Mut||node(a).op==Move){fail(4,x);return Bottom;}
 lower(a,Str);emit(RtOp,RtStrCmp);return Named+OrderingItem;}
 int sig=traitMethod(receiver,x);
 // A method of the type itself comes before those of its traits.
 if(sig!=-1){int decl=nominal(receiver);if(decl>=0&&dotMethod(decl,x)>=0)sig=-1;else if(sig==-2){fail(4,x);return Bottom;}}
 if(sig>=0){
 if(explicitArgs){fail(4,x);return Bottom;}
 if(d[sig].muts&1){h->no=start;live=names;pending=base;}
 return traitCall(sig,x,args,b,receiver,want,handled);}
 if(under(receiver)!=receiver){
 int f=dotMethod(receiver-Named,x);if(f<0)receiver=under(receiver);}
 // What the compiler provides itself takes no type arguments.
 // An immutable string already owns its bytes. Only an explicit view
 // parameter offers to_owned(), never a plain str or a shadowing local.
 if(receiver==Str&&!explicitArgs&&!a&&node(b).op==Var&&eq(x,"to_owned")){
 int id=node(b).b-1;
 if(unsigned(id)<unsigned(self->count)&&(self->views>>id&1))return Str;}
 if(!explicitArgs&&!a&&t[x].len==5&&eq(x,"clone")&&cloned(*this,receiver,x))return receiver;
 if(!explicitArgs&&number(receiver))if(int ty=numericMethod(*this,receiver,x,a))return ty;
 int decl=nominal(receiver);dest=decl<0?builtin(receiver,x):dotMethod(decl,x);
 if(dest<0&&!explicitArgs&&!a&&types.elem(receiver)&&eq(x,"len")){length(receiver);return U64;}
 if(dest<0&&!explicitArgs&&receiver==Str)return strMethod(*this,x,a);
 if(dest<0&&!explicitArgs&&types.kind(receiver)==SimdOf)return simdMethod(*this,receiver,x,a);
 if(dest>=0&&d[dest].count&&d[dest].muts&1){
 // The callee writes through it, so pass its address instead.
 h->no=start;live=names;pending=base;if(!writable(b))fail(4,x);coercePlace(d[dest].types[0],place(b));}
 else if(dest>=0){
 if(d[dest].moves&1)owned(receiver,1);
 else if((node(b).op==Index||node(b).op==Member)&&d[dest].count&&!types.isSlice(d[dest].types[0]))isolateRead(b,dest,a);
 if(d[dest].count)coerce(d[dest].types[0],receiver);} // an array may be the receiver of a method of slices
 pending=base+1;b=0;}
 // A type decides which methods there are, so a build does not report this one in a test.
 if(dest<0||(!b&&d[dest].tag!=Fn)){fail(r->quiet&&receiver?4:10,x);return 0;}
 if(d[dest].optional){supply(dest,args,receiver!=0);a=args;}
 return invoke(dest,x,a,b?service:-1,receiver,explicitArgs,want,handled);}
#include "lower_generic_fail.cuh"
// A build is silent about a type error in a test, see Report::quiet, but the error ends the worker.
// This reports the first name in nodes 1 to count that neither the test nor the program declares.
// A name that the test binds anywhere counts as bound, so a use outside its block is missed.
D __noinline__ void Lower::unbound(int count){
 // A failed test emits no code. Reuse pc for an open-addressed set of
 // bindings and its discarded IR for path-head flags. shape() reserves
 // at least twice the node capacity in ops, even for a failed lowering.
 int size=2*count;
 for(int j=0;j<count;j++){h->pc[2*j]=h->pc[2*j+1]=-1;h->ir[j].a=0;}
 auto slot=[&](int x){
 int p=Names::hash(*this,x)%unsigned(size);
 while(h->pc[p]>=0&&!same(h->pc[p],x))if(++p==size)p=0;
 return p;};
 for(int j=1;j<=count;j++){
 Node&u=node(j);int op=u.op;
 if(op==Let||op==ParamDecl||op==PatBind||op==PatField||op==For)h->pc[slot(u.pos)]=u.pos;
 int head=op==Member?u.a:op==Call?u.b:op==Variant?u.c:0;
 if(head>0&&head<=count)h->ir[head-1].a=1;}
 int first=0x7fffffff;
 for(int j=1;j<=count;j++){
 int x=node(j).pos;if(node(j).op!=Var&&(node(j).op!=Call||node(j).b||upper(x)))continue;
 if(h->ir[j-1].a||h->pc[slot(x)]>=0)continue;
 bool known=find(x)>=0;
 for(int q=0;q<self->count&&!known;q++)known=same(self->fields[q],x);
 if(!known)first=min(first,x);}
 if(first!=0x7fffffff)fail(10,first);}
// Calls function dest. service is the one an operation belongs to, or -1. receiver is the type of
// the value already on the stack, or 0. explicitArgs is a list of nodes, minus a list of types, or 0.
D __noinline__ int Lower::invoke(int dest,int x,int a,int service,int receiver,int explicitArgs,int want,bool handled){
 Decl&target=d[dest];
 if(target.io&~self->io||(target.fails&&!target.forwardRow&&!handled))fail(9,x);
 // Every value is one word, so a generic body is compiled once, with rigid type
 // parameters. Only its signature is instantiated per call.
 int bound[MaxFields]={},n=0;
 // Blood stores a default call without type arguments. Each written type
 // must therefore be recoverable from its expected result alone.
 if(floor&&explicitArgs>0){
 if(!want||!types.unify(target.ret,want,bound)){fail(5,x);return Bottom;}
 for(int arg=explicitArgs;arg;arg=node(arg).next)
 if(n>=target.generics||bound[n++]!=node(arg).a){fail(5,x);return Bottom;}
 }else for(int arg=explicitArgs;arg&&!r->error;arg=arg<0?-types.b(-arg):node(arg).next){
 if(n>=target.generics){fail(4,x);return 0;}
 bound[n++]=arg<0?types.a(-arg):node(arg).a;}
 if(explicitArgs&&n!=target.generics){fail(4,x);return 0;}
 if(receiver&&(!target.count||!types.unify(target.types[0],receiver,bound))){fail(4,x);return Bottom;}
 if(want&&target.generics&&target.ret!=Unit&&open(target.ret,bound)&&!types.unify(target.ret,want,bound))
 for(int q=n;q<target.generics&&!receiver;q++)bound[q]=0;
 int row=target.forwardRow?types.b(target.fails):target.fails,spliced=0;
 n=receiver?1:0;
 for(int z=a;z&&!r->error;z=node(z).next){
 if(n>=target.count){fail(4,x);return 0;}
 bool mut=target.muts>>n&1;if(mut)h->owns=1;
 if(mut!=(node(z).op==Mut)||(node(z).op==Move&&!(target.moves>>n&1)))fail(4,node(z).pos);
 direct=true;
 if(target.moves>>n&1&&!target.generics&&target.tag==Fn&&types.isSlice(target.types[n]))handed(z,target.types[n]);
 else argument(z,target.types[n],bound,target.generics,target.moves>>n&1);
 if(!(target.moves>>n&1)&&!types.isSlice(target.types[n]))indexedArgument(z,service>=0?-1:dest);
 if(target.forwardRow&&!r->error&&types.kind(target.types[n])==Failing){
 // With an error of its own the callee returns either kind, and its row lists both.
 int&out=(target.flags&InlineHint)&&!types.b(target.fails)&&node(z).op==Closure?spliced:row;
 out=callbackErrors(*this,z,out);}
 n++;}
 if(row&&!handled)fail(9,x);
 if(spliced&&row)fail(5,x); // mixed rows need separate exits to distinguish a spliced failure
 if(spliced)pending-=n;
 for(int q=0;q<target.generics;q++)if(!bound[q])fail(4,x);
 if(n!=target.count)fail(4,x);
 dictionaries(target,bound,x);
 if(guard&&(service>=0||barred(target)))fail(5,x);
 for(int q=0;q<target.needs;q++)authority(target.need[q],x);
 n+=target.bounds+target.needs;
 if(target.layouts)n+=layoutArguments(*this,dest,bound,x);
 if(service>=0){
 if((target.flags&OtherTarget)&&!targetDead())fail(5,x);
 authority(service,x);int direct=-1,end=-1;
 // An extern service that no layer provides has 0 for a provider.
 if(target.intrinsic){emit(Dup);direct=emit(Zero);}
 emit(CallSlot,n+1,target.slot);
 if(target.intrinsic){end=emit(Jump);patch(direct);emit(Invoke,dest,n+1);patch(end);}}
 else if(target.intrinsic&&!target.count&&targetIntrinsic(target.intrinsic,target.ret));
 else if(target.intrinsic){callSite=x;expandIntrinsic(*this,target,bound,target.intrinsic,BufOf);}
 else emit(Invoke,dest,n);
 if(target.fallible&&(!target.forwardRow||row||spliced))emit(PushError);
 if(spliced)passInline(*this,spliced,x);
 // The parent reads these. Arguments may have set them on the way here.
 raised=row;
 if(linear(target.ret)||target.views>>ViewHeld||(receiver&&(target.muts|target.moves)&1))h->owns=1;
 refer(dest);return target.generics?types.subst(target.ret,bound):target.ret;}
D __noinline__ int Lower::match(Node v,int want,int own){
 int x=v.pos,ty=lower(v.a);pending--;
 int old=live,id=bind(-1,ty);emit(Store,id);
 if(types.kind(ty)==TupleOf)pairArms(v.b);
 int decl=nominal(ty),result=Bottom,end=-1;
 bool variants=decl>=0&&d[decl].tag==Enum,closed=false;
 U seen=0,all=variants?members(d[decl].count):3;
 for(int arm=v.b;arm&&!r->error;arm=node(arm).next){
 Node pat=node(arm);int miss=-1,armScope=live;
 if(closed){fail(4,pat.pos);break;}
 // Record what this arm covers for certain.
 U covers=0;int plain=-1;bool either=node(pat.b).op==PatOr;
 if(irrefutable(pat.b))covers=all;
 else for(int q=either?node(pat.b).a:pat.b;q;q=either?node(q).next:0){
 Node&p=node(q);
 if(either&&irrefutable(q))covers=all;
 else if(p.op==PatVariant&&variants){
 bool whole=true;for(int z=p.a;z;z=node(z).next){
 // A named field wraps its subpattern. Shorthand binds the entire field.
 int sub=node(z).op==PatField?node(z).a:z;
 if(sub&&!irrefutable(sub)){whole=false;break;}}
 int tag=field(ty,p.pos,Enum);if(tag<0)break;
 if(seen>>tag&1){fail(4,p.pos);break;}
 if(whole)covers|=1ull<<tag;
 if(!either&&!p.a&&!p.c&&p.b<0)plain=tag;}
 else if(p.op==PatTuple&&types.kind(ty)==TupleOf)covers|=tupleCoverage(q,seen);
 else if(p.op==PatLit&&ty==Bool&&node(p.a).op==Literal){
 U test=eq(node(p.a).pos,W("true"))?2:1;
 if(seen&test)fail(4,p.pos);
 covers|=test;}}
 if(pat.c)covers=0;
 bool sure=variants&&node(pat.b).op==PatVariant&&(seen|covers)==all;
 if(plain<0)pattern(pat.b,id,ty,miss,sure);
 else if(!sure){emit(Load,id);if(d[decl].arity)emit(Field,0);emit(Push,0,plain);emit(Eq,U64);miss=emit(Zero,miss);}
 if(pat.c){bool outer=guard;guard=true;lower(pat.c,Bool);guard=outer;pending--;miss=emit(Zero,miss);}
 seen|=covers;closed=(seen&all)==all;
 owning=own;
 int branch=lower(pat.a,result==Bottom||want==Bottom?want:result);pending--;
 if(want==Bottom&&branch!=Bottom)branch=Unit;
 live=armScope;if(result==Bottom)result=branch;
 if(miss>=0){end=emit(Jump,end);patchChain(miss);}
 else if(node(arm).next&&!closed)fail(4,pat.pos);}
 if(!v.b||(!closed&&!r->error&&!enumCoverage(v.b,ty)))fail(4,x);
 patchChain(end);live=old;return result;}
// A struct literal. They nest deeply, so the arrays only some of them need are in the functions below.
D __noinline__ int Lower::build(Node&v,int want){
 int c=v.c,x=v.pos,j=c>0?nominal(c):c<0?nominal(want):find(x);
 if(j<0||d[j].tag!=Struct){fail(4,x);return Bottom;}
 if(closed(j)){fail(10,x);return Bottom;}
 if(d[j].flags&Linear)h->owns=1;
 return d[j].generics?buildGeneric(v,want,j):fields(v,j,nullptr);}
D __noinline__ int Lower::buildGeneric(Node&v,int want,int j){
 int bound[MaxFields]={},c=v.c;
 if(c>0)nominal(c,bound);else if(want&&nominal(want)==j)nominal(want,bound);
 return fields(v,j,bound);}
// Four bits of slots for each value on the stack: the field it belongs to.
D __forceinline__ int Lower::fields(Node&v,int j,int*bound){
 static_assert(MaxFields<=16);
 if(d[j].count>MaxFields)return wide(v,j,bound);
 int n=0;U slots=0;unsigned seen=0;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 int slot=fieldOf(j,node(z).pos,Struct);
 if(slot<0||seen>>slot&1){fail(4,node(z).pos);return 0;}
 seen|=1u<<slot;slots|=(U)slot<<4*n++;
 argument(node(z).a,d[j].types[slot],bound,d[j].generics);}
 if(v.b){slots=rest(v,j,bound,slots,n,seen);if(r->error)return Bottom;n=d[j].count;}
 if(n!=d[j].count){fail(4,v.pos);return Bottom;}
 if(shuffled(slots,n))reorder(slots,n);
 emit(Pack,n);return instance(j,bound,v.pos);}
// A record with more fields than slots has bits for. Every value waits in a local of its own. These
// are made first, in the order of the fields, so no table of them stays on the stack while literals nest.
D __noinline__ int Lower::wide(Node&v,int j,int*bound){
 int old=live;U given=0;
 for(int z=v.a;z;z=node(z).next){
 int slot=fieldOf(j,node(z).pos,Struct);
 if(slot<0||given>>slot&1){fail(4,node(z).pos);return Bottom;}
 given|=1ull<<slot;}
 if(!v.b&&given!=members(d[j].count)){fail(4,v.pos);return Bottom;}
 int first=h->nl;for(U q=given;q;q&=q-1)bind(-1,U64);
 for(int z=v.a;z&&!r->error;z=node(z).next){
 int slot=fieldOf(j,node(z).pos,Struct);
 argument(node(z).a,d[j].types[slot],bound,d[j].generics);
 emit(Store,first+__popcll(given&((1ull<<slot)-1)));pending--;}
 if(r->error)return Bottom;
 spread(v,j,bound,first,given);live=old;
 return r->error?Bottom:instance(j,bound,v.pos);}
// Packs the values wide() has stored, with the fields that are not given from the base.
D __noinline__ void Lower::spread(Node&v,int j,int*bound,int first,U given){
 int base=-1,ty=0,from[MaxFields]={};
 if(v.b){
 h->owns=1;ty=lower(v.b,d[j].generics?0:j+Named);emit(Store,base=bind(-1,ty));pending--;
 if(nominal(ty,from)!=j){fail(4,v.pos);return;}}
 for(int slot=0;slot<d[j].count&&!r->error;slot++,pending++){
 if(given>>slot&1){emit(Load,first++);continue;}
 int part=types.subst(d[j].types[slot],from);
 if(bound&&open(d[j].types[slot],bound))types.unify(d[j].types[slot],part,bound);
 emit(Load,base);emit(Field,slot);owned(part,1);}
 emit(Pack,d[j].count);}
// The remaining fields come from the base, which is evaluated last.
D __noinline__ U Lower::rest(Node&v,int j,int*bound,U slots,int n,unsigned seen){
 h->owns=1;
 int old=live,ty=lower(v.b,d[j].generics?0:j+Named),base=bind(-1,ty);emit(Store,base);pending--;
 if(nominal(ty)!=j){fail(4,v.pos);return 0;}
 int from[MaxFields]={};nominal(ty,from);
 for(int slot=0;slot<d[j].count;slot++){
 if(seen>>slot&1)continue;
 int part=types.subst(d[j].types[slot],from);
 if(bound&&open(d[j].types[slot],bound))types.unify(d[j].types[slot],part,bound);
 emit(Load,base);emit(Field,slot);owned(part,1);pending++;slots|=(U)slot<<4*n++;}
 live=old;return slots;}
D __noinline__ int Lower::tuple(Node&v,int want){
 int n=0,q=types.kind(want)==TupleOf?types.a(want):0;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 if(n++==MaxFields){fail(8,v.pos);return Bottom;}
 consume(z,q?types.a(q):0);if(q)q=types.b(q);}
 if(r->error)return Bottom;
 // Each element left its type in the tree. The list is made from its end.
 int list=0;
 for(int j=n-1;j>=0;j--){int z=v.a;for(int k=0;k<j;k++)z=node(z).next;list=types.make(Cons,node(z).ty,list);}
 emit(Pack,n);return types.make(TupleOf,list);}
// A for loop over the items of a list, or over a range that is a value.
D __noinline__ int Lower::overList(Node&v){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 h->owns=1;
 int other=orElse;orElse=0;
 LoopScope here{-1,-1,pending,live};LoopScope*outer=loop;
 int before=live;if(other){here.result=bind(-1,U64);here.ty=orWant;}
 bool mut=node(b).op==Mut;if(mut)b=node(b).a;
 if(mut&&!writable(b))fail(4,x);
 int whole=lower(b),list=collectionType(*this,whole),elem=types.elem(list);
 if(int ty=node(a).next;ty&&ty!=(list==Named+RangeItem?U64:elem))fail(4,x);
 if(list==Named+RangeItem){
 if(mut||node(a).op!=PatBind)fail(4,x);
 int range=bind(-1,list),end=bind(-1,U64),at=bind(node(a).pos,U64);emit(Store,range);
 emit(Load,range);emit(Field,0);emit(Store,at);emit(Load,range);emit(Field,1);emit(Store,end);
 int mark=heapMark(),top=emit(Load,at);emit(Load,end);emit('<',U64);int out=emit(Zero);
 pending=here.base;loop=&here;lower(c,Bottom);emit(Drop);loop=outer;
 patchChain(here.continues);emit(Load,at);emit(Push,0,1);emit('+',U64);emit(Store,at);
 repeat(top,mark);patch(out);return ended(here,before,other);}
 if(!elem)fail(4,x);
 int xs=bind(-1,list),id=bind(-1,U64);emit(Store,xs);emit(Push);emit(Store,id);
 int mark=heapMark(),start=emit(Load,id);emit(Load,xs);length(list);emit('<',U64);int z=emit(Zero);
 pending=here.base;loop=&here;
 int names=live,miss=-1,named=!lasting(b)?EachFresh:node(b).op==Move&&list!=whole?Alias:Each; // a moved Vec gives its items away
 emit(Load,xs);emit(Load,id);at(list,mut);
 if(node(a).op==PatBind){int item=bind(node(a).pos,elem,mut?ByAddress:named);node(a).b=item+1;emit(Store,item);}
 else{
 if(mut||!irrefutable(a))fail(4,x);
 int item=bind(-1,elem);emit(Store,item);pattern(a,item,elem,miss);
 for(int q=item+1;q<h->nl;q++)if(h->locals[q].ref==Alias)h->locals[q].ref=named;}
 lower(c,Bottom);emit(Drop);loop=outer;live=names;
 patchChain(here.continues);
 emit(Load,id);emit(Push,0,1);emit('+',U64);emit(Store,id);
 repeat(start,mark);patch(z);return ended(here,before,other);}
D __noinline__ int Lower::extended(Node v,int want,int own){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 switch(v.op){
 case Mut:{
 if(!writable(a))fail(4,x);
 int ty=place(a);if(types.isSlice(want)&&under(ty)==Str)fail(4,x); // text never lends its bytes
 return coercePlace(want,ty);}
 case Assert:
 if(!a){emit(Push);emit(Check);return Bottom;}
 lower(a,Bool);emit(Check);emit(Push);return Unit;
 case Repeat:{
 // The value is evaluated once. Each element then owns its copy.
 int ty=consume(a,types.elem(want)),n=0;
 for(int j=0;j<t[b].len;j++){
 int q=s[t[b].pos+j];if(q=='_')continue;
 if(q<'0'||q>'9'||n>HeapWords/10){fail(4,b);return Bottom;}
 n=n*10+q-'0';}
 int result=types.array(ty,n);if(!n||!result){fail(4,b);return Bottom;}
 emit(Fill,n);if(whole(ty))duplicate(result);return result;}
 case Span: // the prelude's Range, whose end is exclusive
 lower(a,U64);lower(b,U64);if(c){emit(Push,0,1);emit('+',U64);}
 emit(Pack,2);return Named+RangeItem;
 case Upto:{ // one past an inclusive end
 int ty=lower(a,want);if(!integer(ty))fail(4,x);
 emit(Push,0,1);emit('+',ty);return ty;}
 case Typed:owning=own;lower(a,b);return b;
 case Quote:return quoteExpr(*this,v);
 case Elsewhere:{
 // Only names change their meaning. Services still come from the caller.
 U space=home,names=spelled;int back=reads,below=floor,old=live;
 enter(b);floor=live+1;spelled=0;owning=own;
 int ty=lower(a,want);home=space;reads=back;floor=below;spelled=names;live=old;return ty;}
 case Is:{
 int ty=lower(a),id=bind(-1,ty),miss=-1;emit(Store,id);pending--;
 pattern(b,id,ty,miss);emit(Push,0,1);
 if(miss>=0){int end=emit(Jump);patchChain(miss);emit(Push);patch(end);}
 return Bool;}
 case LetPat:{
 int old=live,ty=consume(b,0);live=old;pending--;
 int id=bind(-1,ty),miss=-1;emit(Store,id);
 pattern(a,id,ty,miss);
 if(miss>=0){
 if(!c){fail(4,x);return Bottom;}
 int names=live,count=names-old,cap=h->names,end=emit(Jump);
 if(h->nl+count>cap||names+count>cap){fail(8,x);return Bottom;}
 for(int k=0;k<count;k++)scope[cap-1-k]=scope[old+k];
 h->names=cap-count;patchChain(miss);live=old;
 if(lower(c)!=Bottom)fail(4,x);
 emit(Drop);patch(end);h->names=cap;
 for(int k=0;k<count;k++)scope[old+k]=scope[cap-1-k];
 live=names;}
 emit(Push);return Unit;}
 case Set:{
 if(!writable(a))fail(4,x);
 int base=pending,ty=place(a);pending=base+1;
 if(c){
 int op=c==PlusEq?'+':c==MinusEq?'-':c;
 bool bits=op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr;
 ty=settle(ty);if(!loose(ty)&&(bits?!integer(ty):!number(ty)))fail(4,x);
 emit(Dup);emit(LoadInd);pending++;lower(b,ty);arithmetic(op,settle(ty));}
 else consume(b,ty);
 emit(StoreInd,settle(ty));emit(Push);return Unit;}
 case Loop:{
 LoopScope here{-1,-1,pending,live};LoopScope*outer=loop;
 int old=live,n=0;
 here.result=bind(-1,U64);here.ty=want;here.state=h->nl;
 for(int z=a;z&&!r->error;z=node(z).next){lower(z);emit(Drop);pending--;n++;
 if(h->nl!=here.state+n){fail(8,x);return Bottom;}} // state locals are contiguous
 here.states=n;
 int mark=heapMark(),start=h->no;pending=here.base;loop=&here;owning=1;
 int ty=lower(b);loop=outer;
 if(ty==Unit){
 emit(Drop);if(n)fail(3,x);
 patchChain(here.continues);repeat(start,mark);}
 else{
 if(ty!=Bottom){
 if(here.ty&&!agree(here.ty,ty))fail(4,x);
 here.ty=ty;emit(Store,here.result);here.exits=emit(Jump,here.exits);}
 patchChain(here.continues);repeat(start,mark);}
 patchChain(here.exits);
 if(here.exits<0){emit(Push);live=old;return Bottom;}
 if(here.ty&&here.ty!=Unit)emit(Load,here.result);else emit(Push);
 live=old;return here.ty?here.ty:Unit;}
 case Gather:h->owns=1;return gather(*this,v,want);
 case Grow:return grow(*this,v);
 case Closure:{
 int kind=types.kind(want),fn=kind==Failing?types.a(want):want;
 if(types.kind(fn)!=FnOf){fail(4,x);return Bottom;}
 closure(v,types.a(fn),types.b(fn),kind==Failing,kind==Failing?types.b(want):0);return want;}
 }
 fail(5,x);return Bottom;}
// Emits a body in line, skipped by a jump, and leaves its record on the stack.
// ret=0 infers the result. Returns the result type.
D __noinline__ int Lower::closure(Node v,int params,int ret,bool fallible,int errors){
 // A result type written on the closure must be the one its context asks for.
 if(v.c){if(ret&&ret!=v.c)fail(4,v.pos);ret=v.c;}
 int skip=emit(Jump),entry=h->no,old=live,base=pending;
 Thunk here{0,live,ret,false,fallible,thunk};LoopScope*outer=loop;Handler*outside=handler;bool nested=acting;
 loop=nullptr;handler=nullptr;acting=false;thunk=&here;
 here.inferErrors=errors&&types.a(errors)==RowE;
 here.errors=here.inferErrors?0:errors;
 here.save=bind(-1,U64);
 int first=h->nl,n=0,q=params;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 Node p=node(z);
 if(!q||(p.a&&p.a!=types.a(q))){fail(4,p.pos);break;}
 bind(p.pos,types.a(q),types.kind(q)==ConsMut?ByAddress:Alias);q=types.b(q);n++;}
 if(q&&!n&&!types.b(q)&&types.a(q)==Unit){bind(-1,Unit);n++;q=0;}
 if(q)fail(4,v.pos);
 int enter=emit(EnterClosure,here.save,U(unsigned(first))|U(n)<<32);
 pending=0;owning=2;
 int got=lower(v.b,ret);
 if(got!=Bottom)finish();
 captures=here.captured;
 if(!here.captured)h->ir[enter].val|=OwnFrame;
 thunk=here.outer;loop=outer;handler=outside;acting=nested;live=old;pending=base;
 patch(skip);emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);
 if(fallible)raised=here.errors;
 return got==Bottom&&ret?ret:got;}
// A named function used as a value: a closure that only forwards its arguments.
D __noinline__ int Lower::functionValue(int dest,int x,int want){
 Decl&f=d[dest];
 int kind=types.kind(want),fn=kind==Failing?types.a(want):want,list=0;
 if(f.intrinsic||f.generics||f.needs||f.io||f.forwardRow||(f.fails&&kind!=Failing)){fail(4,x);return Bottom;}
 for(int j=f.count-1;j>=0;j--)list=types.make(f.muts>>j&1?ConsMut:f.moves>>j&1?ConsMove:Cons,f.types[j],list);
 int ty=types.make(FnOf,list,f.ret);
 if(want&&fn!=ty){fail(4,x);return Bottom;}
 int skip=emit(Jump),entry=h->no,old=live;
 Thunk here{0,live,f.ret,false,kind==Failing&&!f.fallible,thunk};thunk=&here;
 here.save=bind(-1,U64);int first=h->nl;
 for(int j=0;j<f.count;j++)bind(-1,f.types[j]);
 emit(EnterClosure,here.save,U(unsigned(first))|U(f.count)<<32|OwnFrame);
 for(int j=0;j<f.count;j++)emit(Load,first+j);
 emit(Invoke,dest,f.count);leave();
 thunk=here.outer;live=old;patch(skip);
 emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);
 if(kind==Failing)raised=f.fails;
 return want?want:ty;}
KERNEL void __maxnreg__(64) resolve(Job g,int part){
 INDEX+g.base;if(!g.mine(i,part))return;
 Decl&d=g.d[i];if((!d.code()&&d.tag!=Test)||(g.keeps()&&d.failure))return;
 // Only l gets the private report. With it in g too, the stack would hold the Job twice.
 Report localReport;Lower l{g,nullptr,&d,0,nullptr,0,0};if(!l.worker(localReport,true,Resolving))return;
 if(g.keeps())localReport.own=&d.failure;
 // The header stays in this worker: every operation counts in it.
 Function own=g.f[i],*h=&own;h->nl=h->no=h->owns=h->mark=0;l.h=h;l.scope=h->scope;l.enter(i);
 for(int j=0;j<d.count;j++)l.bind(d.fields[j],d.types[j],d.muts>>j&1?ByAddress:d.moves>>j&1?0:Alias);
 for(int j=0;j<d.bounds;j++)l.bind(-1,d.bound[j]);
 for(int j=0;j<d.needs;j++)l.bind(-1,Named+d.need[j]);
 for(unsigned mask=d.layouts;mask;mask&=mask-1)l.bind(-1,U64);
 if(d.owner>=0)l.bind(-1,U64);
 if(i==g.r->entry&&d.slot){
 for(int j=0;j<d.slot&&!l.r->error;j++)l.standard(d.need[j]);
 // What only the default layers need is out of reach of main.
 for(int j=0;j<l.live;j++){
 Local&v=h->locals[h->scope[j]];bool asked=false;
 for(int q=0;q<d.slot;q++)asked|=v.ty==Named+d.need[q];
 if(!asked)v.ty=U64;}}
 if(d.tag==Refined)if(int ty=l.under(Named+i);ty>=Named&&ty<Open&&l.d[ty-Named].tag==Refined){l.fail(4,d.begin);return;}
 if(d.tag==Test){
 int nodes=h->nn;localReport.quiet=true;l.lower(h->root);if(l.opened&&!localReport.error)l.close();
 if(int e=localReport.error;e&&e!=8&&e!=10){localReport.error=0;l.unbound(nodes);}
 g.f[i].nl=g.f[i].no=g.f[i].owns=0;return;}
 if(g.keeps()){runtimeBody(l,d,i);if(h->mark)return;}
 int root=h->root;
 if(!d.intrinsic&&h->tree[root].op==Contract){
 l.rules=h->tree[root].a;root=h->tree[root].b;l.contract(l.rules,-1);
 bool any=false;for(int q=l.rules;q;q=h->tree[q].next)any|=!h->tree[q].a;
 if(!any)l.rules=0;}
 if(d.tag==Const&&l.record(d.ret)){
 // A record is built on first use and kept.
 l.emit(Slot,i);l.emit(LoadInd);int make=l.emit(Zero);
 l.emit(Slot,i);l.emit(LoadInd);l.leave();l.patch(make);
 l.emit(Slot,i);l.pending++;l.consume(h->root,d.ret,2);l.emit(StoreInd);
 l.emit(Slot,i);l.emit(LoadInd);
 }else if(d.tag==Layer)l.construct();else if(d.tag==Sig&&d.intrinsic)l.external();else{
 // A body of one expression needs no level for its block.
 Node&v=h->tree[root];int only=v.op==Block&&v.a&&!h->tree[v.a].next?v.a:0;
 if(only){int kind=h->tree[only].op;if(kind==Let||kind==LetPat||kind==Defer)only=0;}
 int ty=l.consume(only?only:root,d.ret,2);v.ty=ty;
 if(d.tag==Const&&!l.r->error)l.checkConst(d.body);}
 l.leave();if(l.opened&&!l.r->error)l.close();
 g.f[i]=own;}
// Counts uses near the worker. A global counter would make each use wait for the one before.
struct Uses{
 Local*locals;int id[16],n[16];
 D void clear(){for(int q=0;q<16;q++)id[q]=-1;}
 D void flush(int q){if(id[q]>=0)locals[id[q]].weight+=n[q];}
 D void add(int j,int weight){
 int q=j&15;if(id[q]!=j){flush(q);id[q]=j;n[q]=0;}
 n[q]+=weight;}
};
#include "x86_region.cuh"
// Weighs the locals of a long function. Its cache would cost a short one more than it saves.
D __noinline__ void weighLong(Function h){
 Uses uses;uses.locals=h.locals;uses.clear();
 for(int j=0;j<h.no;j++){
 int op=h.ir[j].op,a=h.ir[j].a;if(op==Load||op==Store)uses.add(a,1);
 if(op==Jump&&a<j)for(int p=a;p<j;p++){
 int op=h.ir[p].op;if(op==Load||op==Store)uses.add(h.ir[p].a,8);}}
 for(int q=0;q<16;q++)uses.flush(q);}
#include "warp_allocate.cuh"
KERNEL void allocate(Job g,int part){
 // It reports nothing, so it needs no report of its own. Without one g stays a plain parameter,
 // and the compiler knows that everything it points to is global memory.
 INDEX+g.base;if(g.r->error||!g.mine(i,part)||!g.d[i].hasBody()||(g.keeps()&&g.d[i].failure))return;
 Function h=g.f[i];
 if(h.no>64)weighLong(h);
 else for(int j=0;j<h.no;j++){
 int op=h.ir[j].op,a=h.ir[j].a;if(op==Load||op==Store)h.locals[a].weight++;
 if(op==Jump&&a<j)for(int p=a;p<j;p++){
 int op=h.ir[p].op;if(op==Load||op==Store)h.locals[h.ir[p].a].weight+=8;}}
 for(int reg=0;reg<4;reg++){
 int best=-1;for(int j=0;j<h.nl;j++)if(!h.locals[j].reg&&h.locals[j].weight>=0&&(best<0||h.locals[j].weight>h.locals[best].weight))best=j;
 if(best<0)break;h.locals[best].reg=reg?11+reg:3;}
 // Most functions neither release memory nor have loops that do, and their mark is 0 already.
 if(h.mark||g.d[i].region>RegionClean||g.d[i].tag==Const)enclose(g,g.d[i],g.f[i]);}
