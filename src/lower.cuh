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
 Constant=773,  // -> static string of a characters, at most 8, which are in val
 // A slice is a buffer header {data, len, cap} that borrows the storage it covers.
 ViewArray, // array record -> slice of all its elements
 ViewAddr}; // slice, index -> address. Traps outside the bounds
// A closure that captures nothing can outlive its parent, so it gets a frame.
constexpr U OwnFrame=1ull<<63;
// The adapter takes a relocated two-word packet, not the creator's frame.
constexpr U PacketFrame=1ull<<62;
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
struct Thunk{int save,base,ret;bool captured,fallible;Thunk*outer;int errors=0;bool inferErrors=false,isWorker=false;};
struct GroupArm{int cell,row;};
struct Handler;
// Local.ref. ByAddress: the word is the address of the value. Alias: a borrowed record. Each: the same,
// named by a for loop. EachFresh: that of a list which no place holds, so it ends with the loop.
// LayerState: one use of what a layer holds, in an operation. It is lent, as by a parameter to read.
// ReadName: a name of a loop that may not be written although the others of its pattern may, as its field is a view.
enum {ByAddress=1,Alias,Each,EachFresh,ScopedTask,LayerState,ReadName};
constexpr int Pinned=-(1<<30); // weight of a local that must stay in the frame
#include "lower_vec.cuh"
constexpr int ShortBody=101;
D __noinline__ void lowerFailure(Report*r,Token*t,int n,int code,int i){
 int pos=t[i].k?t[i].pos:n;
 if(code==ShortBody)shortBody(r,pos);else r->reduce(code,pos);}
struct Lower;
D __noinline__ bool clonable(Lower&,int);
struct Lower:Job{
 // Recursive lowering keeps a frame per expression. Comparing one byte
 // at a time here keeps the two unaligned word loads out of those frames.
 D bool same(const Token&v,int j){
 const Token w=t[j];if(!w.k||v.len!=w.len)return false;
 for(int z=0;z<v.len;z++)if(s[v.pos+z]!=s[w.pos+z])return false;
 return true;}
 D bool same(int i,int j){
 if(!k(i)||!k(j)||t[i].len!=t[j].len)return false;
 for(int z=0;z<t[i].len;z++)if(s[t[i].pos+z]!=s[t[j].pos+z])return false;
 return true;}
 D void fail(int code,int i){lowerFailure(r,t,n,code,i);}
 Function*h;Decl*self;int depth,*scope,live,pending;
 U top=stackAt(); // where this worker started
 LoopScope*loop=nullptr;
 Thunk*thunk=nullptr;
 // Set for the next expression only. 1: its value gets a new owner. 2: it leaves
 // the function. Reading a record from a place then has to copy it.
 // On the way back up it holds ~n when a Member or Call refers to n, see struct Node.
 int owning=0;
 // The number of operations right after a constant, a choice with one in an arm or a part of either was read for a look
 // only. After a copy of one for a new owner it is ~n, and an arm needs no second copy.
 int lent=-1;
 int typeSteps=0,callSite=0; // per-function budget for recursive type walks and intrinsic error site
 short sizeCacheCap=0,sizeCacheUsed=0;
 D void refer(int n){owning=~n;}
 bool guard=false; // inside a match guard or a rule, which only reads
 bool captures=false; // the last closure used its parent's locals
 bool passing=false; // inside an argument of a call
 bool splicing=false; // the next closure may fail, though its type does not say so. See calledBack()
 bool direct=false; // the next expression is an argument, where a closure may capture
 bool callsBack=false; // a closure fails whose type does not say so, see callbackErrors()
 bool emittingClone=false; // only in emitClones, after the marking kernels finish
 bool gives=false; // some callback may return a view, see Owner::callbacks()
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
 if(h->no>=h->ops){fail(ShortBody,self->name);return 0;}
 int j=h->no++;h->ir[j]={op,a,value};return j;}
 // emit() and load() for functions that ordinary programs never enter: a call at each use instead of its 60 to 100
 // instructions. What every function goes through calls emit().
 D __noinline__ int put(int op,int a=0,U value=0){return emit(op,a,value);}
 D __noinline__ void putLoad(int id){load(id);}
 // An operator of the source. Under @overflow(wrap) it wraps, and shifts mask their count.
 D void arithmetic(int op,int ty){
 if(self->flags&Wraps&&wrapped(op,ty))return;
 emit(op,ty);}
 D __noinline__ bool wrapped(int op,int ty){
 if(floating(ty))return false;
 int w=op=='+'?Num::WrapAdd:op=='-'?Num::WrapSub:op=='*'?Num::WrapMul:op==Neg?Num::WrapNeg:op==Num::Shl?Num::WrapShl:op==Num::Shr?Num::WrapShr:-1;
 if(w<0)return false;
 emit(Num::Intrinsic,settle(ty),w);return true;}
 D void patch(int j){h->ir[j].a=h->no;}
 // Copying a scalar can break no ownership rule. Anything else calls for own.cuh.
 D bool scalarType(int ty){ty=under(ty);return loose(ty)||(ty>0&&ty<Named&&ty!=Str&&!param(ty));}
 // Copied when it gets another owner, so there is nothing to follow: a scalar or an array of them.
 D bool copied(int ty){ty=under(ty);while(types.isArray(ty))ty=under(types.a(ty));return scalarType(ty);}
 D bool linear(int ty){
 for(int q=0;q<8&&ty>=Composite;q++){int k=types.kind(ty);if(k!=OptionOf&&k!=ArrayOf&&k!=Instance)return false;ty=types.a(ty);}
 return ty>=Named&&ty<Open&&d[ty-Named].flags&Linear;}
 // Whether a local of this type must be consumed, or may have to be. See Owner::linear.
 D __noinline__ bool owes(int ty,int level=0){
 if(ty<Named||level>8)return level>8;
 int k=types.kind(ty);
 if(k==OptionOf||k==ArrayOf)return owes(types.a(ty),level+1);
 if(k==ResultOf)return owes(types.a(ty),level+1)||owes(types.b(ty),level+1);
 if(k==TupleOf||k==Instance){
 for(int q=k==TupleOf?types.a(ty):types.b(ty);q;q=types.b(q))if(owes(types.a(q),level+1))return true;
 if(k==TupleOf)return false;ty=types.a(ty);}
 return ty<Open&&(d[ty-Named].flags&Linear||d[ty-Named].facts&HasLinear);}
 // Around a loop: what a pass allocates may be released at its end, see region.cuh.
 D int heapMark(){
 // guardedValue scans backwards before the back edge is emitted. Keep
 // a barrier at loop entry even when no local is available for a mark.
 if(h->nl+4>=h->names){emit(HeapNop);return -1;}
 int id=hidden(U64);h->locals[id].weight=Pinned;h->mark=1;emit(HeapMark,id,h->nl);return id;}
 D void repeat(int start,int mark){if(mark>=0)emit(HeapReset,mark);emit(Jump,start);}
 U spelled=0; // one bit per spelling bound so far, so most other names need no scan
 D int bind(int name,int ty,int ref=0){
 if(h->nl>=h->names){fail(ShortBody,self->name);return 0;}
 if(name>=0){spelled|=mark(name);if(ty>=Named&&!h->owns&&owes(ty))h->owns=1;} // a number never owes, so it needs no call
 int j=h->nl++;scope[live++]=j;h->locals[j]={name,ty,thunk?Pinned:1,0,ref};return j;}
 // A local that code reaches by its number alone. It stays out of the scope, where every lookup would pass it.
 D int hidden(int ty){int old=live,j=bind(-1,ty);live=old;return j;}
 // Keep the capture checks out of each inlined local lookup.
 D __noinline__ void captureLocal(int j){
 for(Thunk*q=thunk;q&&j<q->base;q=q->outer){q->captured=true;h->locals[scope[j]].weight=Pinned;if(!copied(h->locals[scope[j]].ty))h->owns=1;}
 }
 // The local at scope position j. A closure reads its parent's frame, whoever calls it.
 D int reach(int j){if(thunk)captureLocal(j);return scope[j];}
 // In line on purpose, and comparing single bytes: as a call of its own it saved registers on every use of a name,
 // which made a plain statement 5 to 10% slower to resolve.
 D int seek(int name){
 const Token v=t[name]; // read once, for all that is asked of it here
 if(!(spelled&mark(v))||!v.k)return -1;
 // A name that stands for a declaration is no local, whatever its text. Asked last, so that other names don't pay for it.
 for(int j=live-1;j>=floor;j--)if(same(v,h->locals[scope[j]].name))return meant(v)>=0?-1:reach(j);
 return -1;}
 D int lookup(int name){int j=seek(name);if(j<0){fail(10,name);return 0;}return j;}
 D void load(int id){emit(Load,id);if(h->locals[id].ref==ByAddress)emit(LoadInd);}
 D void address(int id){
 if(h->locals[id].ref==ByAddress)emit(Load,id);
 else{h->locals[id].weight=Pinned;emit(LocalAddr,id);}}
 D Node&node(int j){return h->tree[j];}
 // Adds the names of a dotted expression to q, unless it starts at a local.
 // Out of line and not unrolled: with its hash loops it is most of any function that it is inlined into.
 D __noinline__ bool dotted(int j,Path&q){
 int names[16],n=0;
#pragma unroll 1
 for(;;j=node(j).a){
 if(n==16)return false;
 int x=node(j).pos;names[n++]=x;
 if(node(j).op==Var){if(valued(x))return false;break;}
 if(node(j).op!=Member)return false;}
#pragma unroll 1
 for(;n;)q.add(*this,names[--n]);
 return true;}
 // Whether name x is a local, or a parameter or let of the layer around.
 D bool valued(int x){return local(x)||(self->owner>=0&&stateful(x));}
 D bool stateful(int x){
 Decl&l=d[self->owner];if(l.tag==Layer&&!floor)for(int j=0;j<l.count+l.slot;j++)if(same(l.fields[j],x))return true;
 return false;}
 // Function x declared on type decl: in the namespace of the type, or in this one.
 D int method(int decl,int x){
 int j=entry(d[decl].name,x,d[decl].space);
 return j<0&&home!=d[decl].space&&!dottedType(decl)?entry(d[decl].name,x,home):j;}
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
 // The name serviceTarget has just looked up for call(): its node, or -1, and what it means.
 int headNode=-1,headIs=0;
 D __noinline__ int head(int j){
 if(j==headNode){headNode=-1;return headIs;}
 if(node(j).op==TypeName)return nominal(node(j).a);
 Path q;
 if(node(j).op==Member){if(!dotted(node(j).a,q))return -2;}
 else{if(node(j).op!=Var)return -1;if(valued(node(j).pos))return -2;}
 int f=q.find(*this,node(j).pos);
 return f<0&&node(j).op==Member&&upper(node(node(j).a).pos)?nested(j):f;}
 // The service or type T.Name.
 D __noinline__ int nested(int j){
 Path above;int a=node(j).a;
 if(node(a).op==Member&&!dotted(node(a).a,above))return -2;
 return above.find(*this,node(a).pos,node(j).pos);}
 // Function x of the namespace that expression j names, -1 without one, -2 when j is a value.
 D __noinline__ int pathCall(int j,int x){
 Path q;if(!dotted(j,q))return -2;
 int f=q.find(*this,x);return f<0?-1:f;}
 // Release the namespace lookup frame before looking up a variant's type.
 D __forceinline__ int pathOrValue(int j,int x){
 int f=pathCall(j,x);if(f!=-1||node(j).op!=Member)return f;
 int of=head(node(j).a);if(of>=0&&d[of].tag==Enum)return -2; // a variant is a value
 // So is a field of a constant, at any depth.
 for(j=node(j).a;;j=node(j).a){
 if(of>=0)return d[of].tag==Const?-2:-1;
 if(node(j).op!=Member)return -1;
 of=head(node(j).a);}}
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
 if(d[decl].copied)copyable(d[decl],args,x);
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
 int j=v.tag==tag?memberOf(*this,v,name):-1;
 if(j>=0){
 if(tag==Enum&&privMember(*this,v,j)&&outside(decl))fail(10,name);
 return j;}}
 fail(4,name);return -1;}
 // True when a private field of struct j may not be changed here.
 D bool sealed(int j,int slot){return privMember(*this,d[j],slot)&&outside(j);}
 // The namespace whose code may open e: that of a.Key for a.Key.Raw. Without a namespace it is the path before
 // the name, which for a method is the name too, less the declared types at its end: M for M.of and M.Key.
 D U realm(const Decl&e){
 int x=e.name,q=x;while(k(q-1)=='.'&&k(q-2)=='a')q-=2;
 U space=upper(q)?e.inside:0,own=0;
 for(;q<x&&!upper(q);q+=2)space=Names::extend(*this,space,q);
 if(space||e.space&&q==x)return q<x?space:e.space;
 for(;q<x||(q==x&&e.member);q+=2){bool type=entry(q,0,space)>=0;space=Names::extend(*this,space,q);if(!type)own=space;}
 return own;}
 // Whether this code is outside the namespace of j. The path of the function that is read counts,
 // not the namespace of its file: a.mk is in namespace a.
 D __noinline__ bool outside(int j){
 Decl&o=d[reads<0?~reads:reads],&e=o.owner<0?o:d[o.owner];
 return (e.member||e.space!=d[j].space)&&realm(e)!=realm(d[j]);}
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
 // Element type lent by a collection to a slice. Strings use a separate read-only conversion.
 D int loanElement(int want,int ty){
 if(want<Composite||ty<Named||!types.isSlice(want))return 0;
 return lentElement(ty);}
 // Keep the Vec and Bytes lookup off the recursive expression path.
 D __noinline__ int lentElement(int ty){
 if(types.isArray(ty))return types.a(ty);
 if(types.kind(ty)==Instance)return vecElement(*this,ty);
 return ty>=Named&&ty<Open&&bytesOwner(*this,ty)?Byte:0;}
 D void coerce(int want,int ty){
 if(want>=Composite&&ty!=want&&types.isSlice(want))emitSlice(ty);}
 D __noinline__ void emitSlice(int ty){
 if(types.isArray(ty))emit(ViewArray);
 else if(types.kind(ty)==Instance)emit(Field,0); // a Vec holds the header that a slice is
 else if(under(ty)==Str)emit(RtOp,RtStrWords);
 else if(ty>=Named&&ty<Open&&bytesOwner(*this,ty))bytesView(*this,ty);}
 // A mut argument needs the address of the borrowed header.
 D int coercePlace(int want,int ty){
 int elem=loanElement(want,ty);if(!elem)return ty;
 int list=types.slice(elem),id=hidden(list);
 emit(LoadInd);coerce(list,ty);emit(Store,id);address(id);return list;}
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
 else{if(minus)x=f.tree[e.a].pos;if((minus?f.tree[e.a].op:e.op)!=Literal)return -1;lowerData(x,ty,minus);}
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
 return types.accepts(want,ty)||(types.isSlice(want)&&loanElement(want,ty)==types.a(want));}
 // Which of the 16 operations from j wait for close(), as bits. Most of a long function does not, and one look at a
 // time would wait for the memory at each of them.
 D __noinline__ unsigned waiting(int j,int end){
 unsigned m=0;int last=min(15,end-1-j);const Op*q=h->ir+j;const bool rests=divisors;
#pragma unroll
 for(int z=0;z<16;z++){
 int op=q[min(z,last)].op,a=q[min(z,last)].a;
 m|=unsigned((op!=Bytes)&(loose(a)|((op==Push)&(a!=0))|(rests&((op=='/')|(op=='%')))))<<z;}
 return m&(2u<<last)-1;}
 D __noinline__ void close(){
 int end=h->no,first=end,after=0; // the first operation that waits, and the end of the last 16 with one
 if(proofs){
 // Any assignment or mut borrow invalidates a refinement, even after
 // the use. A let initializer is a Store too, but has no Assign node.
 for(int i=1;i<=h->nn;i++){
 Node&v=node(i);
 if(v.op==Assign&&v.c>0&&h->locals[v.c-1].reg)fail(4,v.pos);}
 for(int j=0;j<end;j++){
 Op&u=h->ir[j];if(u.op==LocalAddr&&h->locals[u.a].reg)fail(4,h->locals[u.a].reg-1);}
 for(int j=0;j<h->nl;j++)h->locals[j].reg=0;}
 for(int at=0;at<end;at+=16)for(unsigned m=waiting(at,end);m;m&=m-1){
 int j=at+__ffs(m)-1;first=min(first,j);after=min(at+16,end);
 Op&u=h->ir[j];if(u.op==Push||!loose(u.a))continue;
 u.a=settle(u.a);if(loose(u.a))continue; // its literal reports it
 int op=u.op;
 if((op==Neg&&!isSigned(u.a)&&!floating(u.a))||
 ((op=='~'||op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr)&&!integer(u.a))||
 (op==Convert&&U(u.a)==u.val))fail(4,self->name);} // a number has no conversion to its own type
 for(int j=0;j<h->nl;j++)h->locals[j].ty=settle(h->locals[j].ty);
 for(int at=first;at<after;at+=16)for(unsigned m=waiting(at,after);m;m&=m-1){
 int j=at+__ffs(m)-1;Op&u=h->ir[j];if(u.op!=Push||!u.a)continue;
 u.a=settle(Open+j);if(loose(u.a)){fail(4,(int)u.val);return;}}
 for(int at=first;at<after;at+=16)for(unsigned m=waiting(at,after);m;m&=m-1){
 int j=at+__ffs(m)-1;Op u=h->ir[j];
 // By this point every earlier literal in a deferred divisor is concrete.
 if(divisors&&(u.op=='/'||u.op=='%')&&u.val){
 h->no=j;checkDivisor(int(u.val),u.a,int(u.val>>32));h->ir[j].val=0;continue;}
 if(u.op!=Push||!u.a)continue;
 h->no=j;lowerData((int)u.val,u.a,u.val>>32);}
 h->no=end;}
 bool opened=false,proofs=false;
 bool divisors=false; // some / or % keeps its divisor for close(), see checkedDivision
 int rules=0; // Rule list with an ensures clause
 // A decimal, hex or binary integer, or a float. Emits exactly one Push.
 D __noinline__ int lowerData(int x,int want,bool negative=false){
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
 int ty=lowerData(q+minus,c.ret,minus);if(ty!=c.ret)fail(4,q);return ty;}
 // The constant keeps its value, so a new owner gets one that shares no list with it.
 emit(Invoke,dest);if(own)separate(c.ret,q);if(record(c.ret))lent=own?~h->no:h->no;return c.ret;}
 // The numeric type with this name, or 0.
 D int scalar(const char*z,int len){
 if(len==2&&z[1]=='8')return z[0]=='u'?Byte:z[0]=='i'?I8:0;
 if(len!=3)return 0;
 int v=(z[1]-'0')*10+z[2]-'0';char c=z[0];
 return v==16?c=='u'?U16:c=='i'?I16:0:v==32?c=='u'?U32:c=='i'?I32:c=='f'?F32:0:v==64?c=='u'?U64:c=='i'?I64:c=='f'?F64:0:0;}
 // Conversion lookup must follow receiver resolution. Keep it out of
 // the recursive call frame while the receiver's rollback state is live.
 D __noinline__ int conversionMethod(int ty,int x){
 const char*z=s+t[x].pos;
 if(z[0]!='t'||z[1]!='o'||z[2]!='_')return 0;
 int to=scalar(z+3,t[x].len-3);if(!to)return 0;
 if(guard&&(floating(ty)||floating(to)||loose(ty)))fail(5,x);
 if(ty!=to)emit(Convert,ty,to);return to;} // close() settles a type that a later use tells
 // An integer or float literal without a suffix takes its type from the other operand.
 D bool bare(int j){
 while(node(j).op==Neg)j=node(j).a;
 if(node(j).op!=Literal)return false;
 int x=node(j).pos;const char*z=s+t[x].pos;int len=t[x].len;
 if(z[0]==39)return true;
 if(z[0]<'0'||z[0]>'9')return false;
 bool hex=len>2&&z[1]=='x'; // f is a digit there
 for(int q=0;q<len;q++)if(z[q]=='u'||z[q]=='i'||(z[q]=='f'&&!hex))return false;
 return true;}
 D void fixed(const char*text){int n=0;U all=0;for(;text[n];n++)all|=U((unsigned char)text[n])<<8*n;emit(Constant,n,all);}
 D void showInto(int ty,int x,int level=0);
 D void showPiece(Node&v,int ty,bool first);
 D void joinPart(Node&v);
 // Whether show() has the text of a type. Others need an operation, see lower_show.cuh.
 D bool shown(int ty){return integer(ty)||floating(ty)||ty==Bool||ty==Str;}
 D void show(int ty,int x){
 if(integer(ty))emit(Show,isSigned(ty)?I64:U64);
 else if(floating(ty)&&ty!=F16)emit(Show,ty);
 else if(ty==Bool){
 int no=emit(Zero);fixed("true");int end=emit(Jump);patch(no);fixed("false");patch(end);}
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
 // 1 + the last one, whose val is 1 + the one before. With `joined` there is a text before it on the
 // stack, and it becomes true when that text is part of the result: an operation of Show gets all of it.
 D __noinline__ void part(Node&v,bool*joined=nullptr){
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
 if(shown(ty)||loose(ty)||r->error){show(ty,x);emit(Cat);}
 else{
 if(joined&&!*joined){*joined=true;int value=bind(-1,ty);emit(Store,value);emit(Cat);emit(Load,value);live--;}
 showInto(ty,x);}
 a=z;j=z-1;}
 emit(Bytes,a,U(end-a)|indent);if(pieces)emit(Cat);}
 // Services: lower_service.cuh
 D bool provider(int need);
 D __noinline__ int taskTimeout(Node&v,int want,int own);
 D __noinline__ int scopedFork(Node&v,int want);
 D __noinline__ int taskFork(Node&v,int want,int frame,int token,int providerId,GroupArm*arm=nullptr);
 D __noinline__ int taskGroup(Node&v,int want,int frame,int token,int providerId);
 D __noinline__ int taskScope(Node&v,int want,int own);
 D __noinline__ int scopeToken(Node&call,int ty);
 D void authority(int need,int x);
 D int state(int pos,int len);
 D int build(int l,int args,int x);D __noinline__ void buildFailed(int l,int base,int x);
 D __noinline__ int stepErrors(int l,bool late);D __noinline__ void closing(int l,int made,int x);
 D __noinline__ int lowerGive(int x,int entries,int body,int want,int own);
 D __noinline__ int provideAll(int x,int entries,int body,int want,int own);
 D bool plainBits(int ty);D bool sees(int e,int from,U&moved,bool cleanup);
 D __noinline__ void construct();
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
 else emit(error?(int)RetError:self->fallible||self->flags&CallsBack?(int)RetOk:(int)Ret);}
 D bool writableLocal(int id){return writableLocal(id,h->locals[id].ref);}
 D bool writableLocal(int id,int ref){
 if(id<self->count)return (self->muts|self->moves)>>id&1;
 return ref!=Each&&ref!=EachFresh&&ref!=ReadName;} // what a loop names is lent, see overList()
 // Only a local, a mut or a move parameter can be written, directly or in part. A call may also get a
 // temporary as mut; an assignment may not, as nothing could read what it wrote.
 D bool writable(int j,bool temporary=true){
 for(;;){Node&v=node(j);
 if(v.op==Member||v.op==Index||v.op==Mut||v.op==Move){j=v.a;continue;}
 if(v.op!=Var)return temporary;
 return writableLocal(lookup(v.pos));}}
 // Emits the address of a place and returns the type stored there.
 D __noinline__ int place(int j){
 Node v=node(j);int x=v.pos,base=pending;
 if(v.op==Mut||v.op==Move)return place(v.a);
 if(v.op==Var){int id=lookup(x);address(id);node(j).b=id+1;return node(j).ty=settle(h->locals[id].ty);}
 if(v.op==Member){
 int slot=0,of=lower(v.a),ty=select(of,x,slot),decl=nominal(of);
 if(decl>=0&&sealed(decl,slot))fail(10,x);
 emit(FieldAddr,slot);pending=base;node(j).c=slot+1;return node(j).ty=ty;}
 if(v.op==Index){
 int list=collectionType(*this,lower(v.a)),k=types.kind(list),ty=(k==ArrayOf||k==SliceOf||k==BufOf)?types.a(list):0;if(!ty)fail(4,x);
 index(v.b);emit(k==ArrayOf?(int)IndexAddr:(int)ViewAddr);pending=base;return ty;}
 // A temporary lives in a hidden local, so writes to it are lost.
 int ty=lower(j),id=bind(-1,ty);emit(Store,id);address(id);pending=base;return ty;}
 // Variables and literals are about half of all nodes. They must not pay for the frame of lowerTree().
 // Nor must a call of a plain function, which most calls are.
 // The compiler places functions by their mangled names. The helpers that nearly every expression runs are named
 // lowerXxxx, nine letters each, so that they lie side by side and no new function gets between them: lowerCall a
 // plain call, lowerData a literal, lowerGive provide with one layer, lowerGoal the function a plain call means,
 // lowerLeaf a name or literal, lowerTree every other node. The same code further apart took up to 4% longer.
 D int lower(int j,int want=0){
 Node&v=node(j);int op=v.op;if(op==Var||op==Literal)return lowerLeaf(j,want);
 if(op==Call&&!v.b){int dest=lowerGoal(v);if(dest>=0)return lowerCall(dest,j,want);}
 return lowerTree(j,want);}
 // Patterns are stored before their parents. Follow a binding up to the
 // scrutinee only for to_owned(), without adding metadata to every local.
 D __noinline__ int bindingSource(int j){
 for(int z=j+1;z<=h->nn;z++){
 Node&v=node(z);
 switch(v.op){
 case PatField:if(v.a==j)j=z;break;
 case PatVariant:case PatStruct:case PatTuple:case PatOr:
 for(int q=v.a;q;q=node(q).next)if(q==j){j=z;break;}
 break;
 case Is:if(v.b==j)return v.a;break;
 case LetPat:case ForIn:if(v.a==j)return v.b;break;
 case Arm:if(v.b==j)j=z;break;
 case Match:if(node(j).op==Arm)for(int q=v.b;q;q=node(q).next)if(q==j)return v.a;
 break;}}
 return 0;}
 // Whether a name of a pattern stands for a field or payload that is declared with a view, or lies in one.
 D __noinline__ bool viewPattern(int j){
 for(int z=j+1;z<=h->nn&&!r->error;z++){
 Node&v=node(z);
 if(v.op==PatField){if(v.a==j)j=z;continue;}
 if(v.op!=PatVariant&&v.op!=PatStruct&&v.op!=PatTuple&&v.op!=PatOr){if((v.op==Arm&&v.b==j)||(v.op==Is&&v.b==j)||(v.op==LetPat&&v.a==j))return false;continue;}
 int n=0,q=v.a;while(q&&q!=j){q=node(q).next;n++;}
 if(!q)continue;
 if(int decl=v.op==PatVariant||v.op==PatStruct?nominal(v.ty):-1;decl>=0){
 Decl&e=d[decl];
 if(v.op==PatStruct){int slot=memberOf(*this,e,node(j).pos);if(slot>=0&&viewField(e,slot))return true;}
 else if(int tag=memberOf(*this,e,v.pos);tag>=0){
 int slot=v.c&2?label(e,tag,node(j).pos):n;
 if(slot>=0&&e.views>>min(e.types[tag]+slot,60)&1)return true;}}
 j=z;}
 return false;}
 // A type alone does not say whether a value was declared as a view.
 D __noinline__ bool viewed(int j){
 for(int n=0;n<32&&j;n++){
 Node&v=node(j);
 if(v.op==Var){
 int id=v.b-1,z=1;if(id<0)return false;
 if(id<self->count)return self->views>>min(id,60)&1;
 for(;z<=h->nn;z++){
 Node&u=node(z);
 if((u.op==PatBind||u.op==PatField)&&u.b==v.b)break;
 if(u.op==Let&&u.c==v.b)break;}
 if(z>h->nn)return v.ty==Str; // inferred view str closure parameter
 if(node(z).op!=Let){if(viewPattern(z))return true;j=bindingSource(z);continue;}
 int q=node(z).pos+1;
 if(k(q)==':'){for(;k(q)!='='&&!line(q+1);q++)if(eq(q+1,W("view")))return true;return false;}
 j=node(z).a;continue;}
 if(v.op==Call)return v.b!=-1&&v.c>0&&d[v.c-1].tag==Fn&&d[v.c-1].views>>ViewNamed;
 if(v.op==Member){
 int decl=nominal(node(v.a).ty);if(decl<0||d[decl].tag!=Struct)return decl<0;
 int slot=fieldOf(decl,v.pos,Struct);return slot>=0&&viewField(d[decl],slot);}
 if(v.op!=Propagate&&v.op!=Default&&v.op!=Index&&v.op!=Move)return false;
 j=v.a;}
 return false;}
 // An empty list or an untyped std.Vec.new() needs the other branch's element type.
 // Explicit type arguments live on the receiver's next link or in a TypeName.
 D bool hollow(int j){
 while(node(j).op==Block&&node(j).a&&!node(node(j).a).next)j=node(j).a;
 Node&v=node(j);
 if(v.op==Vector)return !v.a;
 if(v.op!=Call||v.a||v.b<=0||!eq(v.pos,"new"))return false;
 Node&receiver=node(v.b);
 if(receiver.next||receiver.op==TypeName||!eq(receiver.pos,"Vec"))return false;
 int decl=head(v.b);return decl>=0&&decl==vecItem(*this);}
 D __noinline__ int lowerLeaf(int j,int want);
 D __noinline__ int chosenNumber(Node&v);
 D __noinline__ int leaveLoop(Node&v);
 D __noinline__ int whiles(Node&v);
 D __noinline__ int loops(Node&v);
 D __noinline__ int overList(Node&v);
 D __noinline__ void isolateItem(Node&v,int elem);
 D __noinline__ int ended(LoopScope&here,int old,int other);
 D __noinline__ void ownPass(int id);
 D __noinline__ int upTo(int end,int ty);
 D __noinline__ int variantOf(Node&v,int want);
 D __noinline__ int slicing(Node&v);
 D __noinline__ int pathMember(int a,int x,int want,int own);
 D __noinline__ int pick(int ty,int x,int own);
 // Indexed reads and choices can require a private value. Explicit moves,
 // mutable places and a plain field keep their usual ownership rules.
 D __noinline__ bool safeArgumentType(int ty,bool indexed);
 D __noinline__ void isolateRead(int j,int dest,int later,const int*bound=nullptr);
 // Until lowering assigns its type, a marked node needs isolation on
 // this path. The mark is local to the current expression tree.
 enum {ChosenArm=-3,InnerArm=-4}; // InnerArm: an if or match that is itself an arm
 D __noinline__ bool canChange(int dest,int later,const int*bound,bool choice);
 D __noinline__ void markArms(Node&v);
 // Only choice nodes pay for the arm walk. An inferred type, a type
 // parameter or a discarded result (Bottom) can still hide an owner.
 D void prepareArms(Node&v,int want,int own){
 if(!own&&v.ty!=ChosenArm&&v.ty!=InnerArm)return;
 if(want>0&&want<Named&&want!=Bottom&&!param(want)){v.ty=0;return;}
 markArms(v);}
 D int armPlace(Node&v,int ty){
 if(v.ty==ChosenArm&&lent!=~h->no)cloneArm(settle(ty),v.pos);
 return ty;}
 D __noinline__ void chooseArgument(int j,int dest,int later,const int*bound);
 D __noinline__ void cloneArm(int ty,int x);
 D void prepare(int j,int dest,const int*bound=nullptr){
 int op=node(j).op;
 if(op==If||op==Match||op==Default||op==Block||(op==Member&&node(node(j).a).op!=Var))chooseArgument(j,dest,node(j).next,bound);}
 // A number is copied with its word, so isolateRead has nothing to do. Most such arguments are numbers.
 D bool mayAlias(int j){
 int op=node(j).op,ty=node(j).ty;
 return (op==Member||op==Index||op==If||op==Match||op==Default||op==Block)&&!(ty>0&&ty<Named&&!param(ty));}
 D void readArgument(int j,int dest,const int*bound=nullptr){
 if(mayAlias(j))isolateRead(j,dest,node(j).next,bound);}
 D __noinline__ int lowerCall(int dest,int j,int want);
 D bool local(int name){
 const Token v=t[name];
 if(spelled&mark(v)&&v.k&&meant(v)<0)for(int j=live-1;j>=floor;j--)if(same(v,h->locals[scope[j]].name))return true;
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
 bool bad=f.fails||f.needs||f.io;for(int q=0;q<f.count&&!bad;q++)bad=holds(*this,f.types[q],Functions);
 return bad;}
 // The method that variantOf found for the short call v, .f(..), when v is lowered a second time. Otherwise -1.
 // Callers test v.c>0 first, which is false for every call that is lowered once.
 D __noinline__ int briefly(const Node&v){
 int j=v.op==Call&&!v.b?v.c-1:-1;
 return j>=0&&d[j].tag==Fn&&d[j].member&&same(d[j].member,v.pos)?j:-1;}
 // The function a bare name calls when nothing about the call has to be inferred, or -1.
 // The test for a short call stands here and not in lower(), which is inlined wherever an operand is lowered.
 D __noinline__ int lowerGoal(const Node&v){
 int x=v.pos;bool shadowed=spelled&mark(x);if(shadowed|(v.c>0))if(shadowed||briefly(v)>=0)return -1;
 int j=find(x);if(j<0)return -1;
 // Tests joined with | and & on the path of every call: the fields load together, and there is one branch.
 Decl&f=d[j];bool plain=(f.tag==Fn)&!f.generics&!f.bounds&!f.intrinsic&!f.forwardRow&(!(f.flags&CallsBack)|(f.rules!=0))&!guard;return plain?j:-1;}
 D __noinline__ bool guardedValue(int want,int ty);
 // want after agreeing with ty, or -1. By value, so that callers keep want in a register.
 D __noinline__ int agreed(int want,int ty,bool exact){
 if(!agree(want,ty,exact)){
 if(exact||want<Named||want>=Open||!guardedValue(want,ty))return -1;}
 coerce(want,ty);return want;}
 D __noinline__ int statementChain(int first);
 D __noinline__ int lowerTree(int j,int want);
 D __noinline__ int elseFirst(Node&v,int own);
 // An index or the bound of a slice: any unsigned number. Its arithmetic stays in its own type, and only
 // the result widens. The one past an inclusive end is u64, so that ..=255 works with a u8.
 D __noinline__ void index(int j){
 Node&v=node(j);
 if(v.op==Upto){index(v.a);v.ty=U64;emit(Push,0,1);emit('+',U64);return;}
 int ty=lower(j,v.op==Literal&&bare(j)?U64:0);if(ty==U64)return;
 int from=under(ty);if(from!=Byte&&from!=U16&&from!=U32&&agreed(U64,ty,false)<0)fail(4,v.pos);}
 D __noinline__ int distant(Node&v,int want,int own);
 D __forceinline__ int visit(Node&v,int want,int own,bool argument);
 D __noinline__ int extended(Node v,int want,int own);
 D __noinline__ int adjoin(int lets,int at,int n);
 D __noinline__ void tailArray(int j,int want);
 D __noinline__ void ofOption(int j,int level=0);
 D __noinline__ int build(Node&v,int want);
 D __noinline__ void fieldDefault(int j,int decl,int ty,int*bound,bool generic);
 D __noinline__ int buildGeneric(Node&v,int want,int j);
 D __forceinline__ int fields(Node&v,int j,int*bound);
 D __noinline__ int wide(Node&v,int j,int*bound);
 D __noinline__ int fieldLocals(Node&v,int j);
 D __noinline__ void storeField(int first,int slot);
 D __noinline__ void spread(Node&v,int j,int*bound,int first);
 D __noinline__ U rest(Node&v,int j,int*bound,U slots,int n,unsigned seen);
 D __noinline__ void reorder(U slots,int n){int a[MaxFields];for(int q=0;q<n;q++)a[q]=slots>>4*q&15;arrange(a,n);}
 D __noinline__ int tuple(Node&v,int want);
 D __noinline__ int match(Node v,int want,int own);
 template<int Words>D __forceinline__ int arms(Node&v,int want,int own,int id,int ty);
 D __noinline__ int manyArms(Node&v,int want,int own,int id,int ty);
 // Only live from the final store in call() to the snapshot at entry
 // to invoke(). A receiver can recurse before that store, and arguments
 // can recurse after the load. Neither needs a record per nesting level.
 struct TargetCall{int dest,x,a,service,receiver,explicitArgs,want;bool handled;};
 TargetCall targetCall;
 enum {InvokeTarget=INT_MIN}; // type IDs are nonnegative
 D __noinline__ int call(Node&u,int want);
 D __forceinline__ int callExpression(Node&u,int want){
 if(u.op==Call&&u.b>0){int dest=serviceTarget(u);if(dest>=0)return serviceCall(dest,u);}
 int ty=call(u,want);if(ty!=InvokeTarget)return ty;
 return invoke();}
 D __noinline__ int serviceTarget(Node&v);
 D __noinline__ int serviceCall(int dest,Node&v);
 D __noinline__ void supply(int dest,int&args,int given);
 D __noinline__ int fetch(int dest,int first,int end);
 D __noinline__ void unbound(int count);
 D __noinline__ int invoke();
 D __noinline__ int closureParameters(const Node&v,int q);
 D __noinline__ int closure(Node v,int params,int ret,bool fallible=false,int errors=0);
 D __noinline__ int functionValue(int dest,int x,int want);D __noinline__ int functionNamed(int j);D bool function(int j){return functionNamed(j)>=0;}
 D __noinline__ int functionType(const Decl&f,int kind);
 D __noinline__ void widenShift(int rty,int ty,int x);
 D __noinline__ int shiftCount(int j,int ty,int x);
 // Whether j, of type ty where a number is wanted, is a vector and the operand of an operator. operation() and unary()
 // test for one themselves. Asked only when the types differ, so that finding the operator may take a search.
 D __noinline__ bool besideNumber(int j,int ty){
 if(types.kind(ty)!=SimdOf)return false;
 for(int z=1;z<=h->nn;z++){
 Node&v=node(z);int op=sourceOp(v.op);
 if(op==Neg||op=='~'){if(v.a==j)return true;continue;}
 if((v.a==j||v.b==j)&&(op=='+'||op=='-'||op=='*'||op=='/'||op=='%'||op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr||
 op==Eq||op==Ne||op=='<'||op=='>'||op==Le||op==Ge))return true;}
 return false;}
 D __forceinline__ int operation(Node&v,int want);
 D __noinline__ int unary(Node&v,int want);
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
    case Num::Shl:if(b>=(U)w)return false;out=(U)((long long)(a<<(64-w+b))>>(64-w));return true;
    case Num::Shr:if(b>=(U)w)return false;out=(U)(sa>>b);return true;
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
 // Match the literal expression against its postfix instructions, right child first.
 // A folded name or call can also emit Push, but is a dynamic divisor in the language.
 D __noinline__ void checkDivisor(int j,int ty,int at){
 int width=intBits(ty);
 if(!width||r->error)return;
 int pc=h->no,depth=0,fuel=128;
 U value=0,mask=~0ull>>(64-width);
 bool wrap=self->flags&Wraps;
 for(;;){
 if(!fuel--||depth>16||!pc)return;
 Node v=node(j);int op=sourceOp(v.op);
 if(op==Block&&v.a&&!node(v.a).next){j=v.a;continue;}
 Op ins=h->ir[--pc];
 if(op==Literal||(op==Neg&&node(v.a).op==Literal)){
 if(ins.op!=Push||ins.a)return;
 value=ins.val;}
 else{
 bool unary=op==Neg||op=='~';
 if(!unary&&op!='+'&&op!='-'&&op!='*'&&op!='/'&&op!='%'&&op!='&'&&op!='|'&&op!='^'&&op!=Num::Shl&&op!=Num::Shr)return;
 if(ins.op!=op&&!(wrap&&ins.op==Num::Intrinsic))return;
 // The low scratch words are free during expression lowering. A negative
 // index means that the right operand is saved alongside its parent.
 if(3*depth+3>h->ops)return;
 h->pc[3*depth++]=j;j=unary?v.a:v.b;continue;}
 while(depth){
 int*frame=h->pc+3*(depth-1);
 int parent=frame[0];Node p=node(parent<0?-parent:parent);
 int code=sourceOp(p.op);
 if(parent>0&&code!=Neg&&code!='~'){
 frame[0]=-parent;frame[1]=(int)value;frame[2]=(int)(value>>32);j=p.a;break;}
 depth--;
 if(code=='~')value=~value;
 else{
 U a=code==Neg?0:value,b=code==Neg?value:(unsigned)frame[1]|((U)(unsigned)frame[2]<<32);
 if(code==Neg)code='-';
 if(wrap&&(code=='+'||code=='-'||code=='*'))value=code=='+'?a+b:code=='-'?a-b:a*b;
 else{
 if(wrap&&(code==Num::Shl||code==Num::Shr))b&=width-1;
 if(!evalBinOp(code,ty,a,b,value))return;}}
 value&=mask;
 if(intSigned(ty)&&(value>>(width-1)))value|=~mask;}
 if(!depth){if(!value)fail(4,at);return;}}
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
 if(v.op!=PatBind)return -1;
 if(v.c)return v.c-1;
 if(!upper(v.pos))return -1;
 int j=find(v.pos);return j>=0&&d[j].tag==Const?j:-1;}
 // Check the qualifier too, so A.Key and B.Key are distinct in patterns.
 D __noinline__ bool patternType(int x,int decl){
 if(!same(x,d[decl].name))return false;
 if(k(x-1)!='.'&&!dottedType(decl))return true;
 int first=x;while(k(first-1)=='.'&&k(first-2)=='a')first-=2;
 Path q;for(;first<x;first+=2)q.add(*this,first);
 return q.find(*this,x)==decl;}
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
 if(slots>(h->ops-2*sizeCacheCap)/2){fail(ShortBody,node(arms).pos);return;}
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
 int n=d[first].count;if(!n||n>64||3*n>h->ops-2*sizeCacheCap)return false;
 U all=members(n),done=0,right=0;
 if(pair){
 int second=nominal(b);if(second<0||d[second].tag!=Enum||d[second].count>64)return false;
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
 if(decl<0||d[decl].tag!=Enum||d[decl].count>64)return false;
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
 // The rest is reached only when enumCoverage could not prove a match, so other programs do not pay for it.
 // The values are split by one test after another, `this place holds that variant or literal`, first
 // yes, then no, until the first arm that takes them is known. A place is its slots from the root, six
 // bits per digit. Slots from 62 on use more than one digit. All ones means overflow. h->pc keeps
 // [count, comparisons done, current arm, size of a small table, a mark per arm, five such tables, then per
 // test: place and value, low and high, twice the arm that asked and one more while the answer is yes]. An arm that is not taken stays so when
 // a test is added, and no arm before the asking one depends on the answer, so the walk goes on at that arm.
 // Text is compared by its spelling, value is then the PatLit node.
 // Every result: 1 taken, 0 not taken, -1 the next test is written behind the others, -2 given up: a limit.
 // A text is a Part, or its parts joined by Cat, the last one outermost.
 D __noinline__ bool sameText(int i,int j){
 for(;;i=node(i).a,j=node(j).a){
 h->pc[1]++;bool more=node(i).op==Cat;if(more!=(node(j).op==Cat))return false;
 int a=more?node(i).b:i,b=more?node(j).b:j;
 if(node(a).op!=Part||node(b).op!=Part||!same(node(a).pos,node(b).pos))return false;
 if(!more)return true;}}
 // The newest answers are read first: the last yes is what most arms ask about.
 D __noinline__ int asked(int base,U place,U value,int total){
 if(!~place)return -2;
 int n=h->pc[0],out=0,mask=h->pc[3]-1,*tab;
 if(base+5*n+5>h->ops-2*sizeCacheCap){fail(ShortBody,self->name);return -2;}
 // Two small tables remember where a yes of this place and an answer about this value were found. They
 // may be out of date, so what they name is compared like any other test.
 U hash=place*0x9E3779B97F4A7C15ull;
 int*yes=h->pc+base-2*mask-2+int(hash>>40&mask),*known=h->pc+base-mask-1+int((hash^value*0xC2B2AE3D27D4EB4Full)>>40&mask);
 for(int i=n+2;i--;){
 int at=i==n+1?*yes:i==n?*known:i;
 h->pc[1]++;
 if(unsigned(at)>=unsigned(n))continue;
 tab=h->pc+base+5*at;
 if(unsigned(tab[0])!=unsigned(place)||unsigned(tab[1])!=unsigned(place>>32))continue;
 U old=unsigned(tab[2])|U(unsigned(tab[3]))<<32;
 bool equal=old==value||(total<0&&sameText(node(int(old)).a,node(int(value)).a));
 if(tab[4]&1){*yes=at;return equal;}
 if(equal){*known=at;return 0;}
 if(i<n)out++;}
 if(total>0&&out==total-1)return 1; // every other value is ruled out
 *yes=*known=n;tab=h->pc+base+5*n;
 tab[0]=int(place);tab[1]=int(place>>32);tab[2]=int(value);tab[3]=int(value>>32);tab[4]=2*h->pc[2]+1;return -1;}
 // The value of a literal or a plain const in a pattern. pattern() has checked both.
 D __noinline__ U patternValue(int j,int ty){
 int at=h->no,q=node(j).a,c=known(node(j));
 if(c>=0)constant(c,0);
 else{bool minus=node(q).op==Neg;lowerData(node(minus?node(q).a:q).pos,ty,minus);}
 U value=h->ir[h->no-1].val;h->no=at;return value;}
 // A match on an enum searches only the variants that no single arm settles, so 242 variants with 16 tested more deeply
 // stay well below. Behind a tuple or a field all variants are searched.
 static constexpr int coverSteps=50000;
 // What was read for a pattern: its value or tag, or for minus a pattern the type and slot of its place.
 D int*noted(int base,int key,bool&known){
 int size=h->pc[3],*e=h->pc+base-5*size+3*int((unsigned(key)*0x9E3779B1u>>12)&(size-1));
 known=e[0]==key;e[0]=key;return e+1;}
 // Every digit 63 stands for 62 more slots and is followed by another digit. The last digit is never 0 or 63, so
 // no path is the start of another and none is all ones.
 D static U coverSlot(U place,int slot){
 for(;;slot-=62){
 if(place>>58)return ~0ull;
 if(slot<62)return place<<6|(slot+1);
 place=place<<6|63;}}
 D __noinline__ int taken(int base,int j,int ty,U place){
 Node&v=node(j);int n=0,got=1;bool old;
 if(++h->pc[1]>coverSteps||stackLow(top))return -2;
 if(v.op==PatWild||(v.op==PatBind&&known(v)<0))return 1;
 if(v.op==PatOr){
 for(int q=v.a;q;q=node(q).next)if((got=taken(base,q,ty,place)))return got;
 return 0;}
 if((v.op==PatBind||v.op==PatLit)&&floating(ty)){fail(4,v.pos);return -2;}
 if((v.op==PatBind||v.op==PatLit)&&ty==Str)return asked(base,place,j,-1);
 if(v.op==PatBind||v.op==PatLit){
 int*e=noted(base,j,old);
 if(!old){U value=patternValue(j,ty);e[0]=int(value);e[1]=int(value>>32);}
 return asked(base,place,unsigned(e[0])|U(unsigned(e[1]))<<32,ty==Bool?2:0);}
 if(v.op==PatTuple){
 int e=types.a(ty);
 for(int q=v.a;q&&e&&got==1;q=node(q).next,e=types.b(e)){
 got=taken(base,q,types.a(e),coverSlot(place,n++));}
 return got;}
 if(v.op!=PatVariant&&v.op!=PatStruct)return -2;
 int decl=nominal(ty),*e=noted(base,j,old);if(decl<0)return -2;
 if(!old)e[0]=v.op==PatStruct||record(v)?-1:field(ty,v.pos,Enum);
 int tag=e[0];bool whole=tag<0;if(r->error)return -2;
 if(!whole)got=asked(base,place,tag,d[decl].count);
 for(int q=v.a;q&&got==1;q=node(q).next,n++){
 int sub=node(q).op==PatField?node(q).a:q;if(!sub)continue;
 e=noted(base,-sub,old);
 if(!old){
 int slot=e[1]=whole?field(ty,node(q).pos,Struct):v.c&2?label(d[decl],tag,node(q).pos):n;if(slot<0)return -2;
 e[0]=instantiate(whole?d[decl].types[slot]:d[decl].params[d[decl].types[tag]+slot],ty);}
 got=taken(base,sub,e[0],coverSlot(place,e[1]));}
 return got;}
 // Sorts the variants of a matched enum. One that its first arm takes whole needs no search, and that arm is marked:
 // match() has refused an arm that repeats it. The others go to deep. 1, or 0 when there is another pattern among
 // the arms, or -1 when no arm names some variant.
 D __noinline__ int sortVariants(int arms,int decl,Marks<MemberWords>&deep){
 Marks<MemberWords>simple;int i=0,last=-1,*mark=h->pc+4;
 for(int arm=arms;arm;arm=node(arm).next,i++){
 Node&a=node(arm);bool either=node(a.b).op==PatOr;
 for(int q=either?node(a.b).a:a.b;q;q=either?node(q).next:0){
 if(irrefutable(q))continue; // behind a guard, or match() would have closed here
 Node&p=node(q);if(p.op!=PatVariant||record(p)){for(;i>=0;i--)mark[i]=0;return 0;}
 int tag=fieldOf(decl,p.pos,Enum);if(tag<0)return -1;
 if(simple.has(tag)||deep.has(tag))continue;
 bool whole=!a.c;
 for(int z=p.a;z&&whole;z=node(z).next){int sub=node(z).op==PatField?node(z).a:z;whole=!sub||irrefutable(sub);}
 if(!whole){deep.add(tag);continue;}
 simple.add(tag);mark[i]=1;last=i;}}
 // A guarded arm for every variant sees those that only a later arm takes.
 i=0;for(int arm=arms;i<last;arm=node(arm).next,i++){
 Node&a=node(arm);bool either=node(a.b).op==PatOr;
 for(int q=either?node(a.b).a:a.b;q;q=either?node(q).next:0)if(irrefutable(q))mark[i]=1;}
 simple.join(deep);
 return simple.covers(Marks<MemberWords>(d[decl].count))?1:-1;}
 // Goes through the values that the first `fixed` tests leave, and marks each arm that takes one.
 D __noinline__ bool search(int arms,int ty,int base,int fixed){
 int*mark=h->pc+4;h->pc[2]=0;
 for(int q=arms;;){
 int got=0;
 for(;q;q=node(q).next,h->pc[2]++){
 got=taken(base,node(q).b,ty,0);
 if(got<0)break;
 if(got)mark[h->pc[2]]=1;
 if(got&&!node(q).c)break; // a guard may let the value through
 got=0;}
 if(got==-1){h->pc[0]++;continue;}
 if(got==-2&&!r->error)fail(8,node(arms).pos);
 if(got!=1)return false;
 int n=h->pc[0];while(n>fixed&&!(h->pc[base+5*n-1]&1))n--;
 h->pc[0]=n;if(n==fixed)return true;
 int i=h->pc[2]=--h->pc[base+5*n-1]/2;
 for(q=arms;i--;)q=node(q).next;}}
 // Whether the arms take every value, and each arm takes one that no arm before it does. In a match on an enum
 // only the variants that need it are searched, one after the other, as if their test had been answered with yes.
 D __noinline__ bool coverage(int arms,int ty){
 int count=0;for(int q=arms;q;q=node(q).next)count++;
 int room=h->ops-2*sizeCacheCap,size=1,base=4+count,*mark=h->pc+4;
 while(size<512&&16*size<room)size*=2;
 base+=5*size;
 if(base+5>room){fail(ShortBody,node(arms).pos);return false;}
 for(int i=0;i<base;i++)h->pc[i]=0;
 h->pc[3]=size;
 Marks<MemberWords>deep;int decl=nominal(ty),sorted=decl>=0&&d[decl].tag==Enum?sortVariants(arms,decl,deep):0;
 if(sorted<0)return false;
 if(!sorted){if(!search(arms,ty,base,0))return false;}
 else for(int tag=0;tag<d[decl].count;tag++)if(deep.has(tag)){
 int*test=h->pc+base;test[0]=test[1]=test[3]=0;test[2]=tag;test[4]=1;h->pc[0]=1;
 if(!search(arms,ty,base,1))return false;}
 for(int q=arms;q;q=node(q).next)if(!*mark++){fail(4,node(q).pos);return false;}
 return true;}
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
 D bool targetDead(int x);D int onLinux(int i,int depth);
 D bool settled(int j);
 D void external();
 D void forC(int j,int ty);
 D void runJob(int x);
 D bool rawThread(const Decl&f){return f.space==StdRuntimeSpace&&!f.member&&eq(f.name,"thread_spawn_raw");}
 D bool threadMember(const Decl&f,const char*name){
 return f.space==StdSysSpace&&f.member&&eq(f.name,"Thread")&&eq(f.member,name);}
 D __noinline__ void checkForward(const Decl&f,int arg,int x);
 D __noinline__ void passJob(int service,const Decl&target,int arg,int x);
 D __noinline__ void threadTypes(Decl&f,int args,int*bound,int x);
 D void callback(int name);
 D __noinline__ int sizeC(int ty,int&align,int level=0);
 D __noinline__ void copyC(int record,int memory,int ty,int at,bool back,int x,int rows=0,int stride=0);
 D int handleWord(int ty);
 D void dictionaries(Decl&target,const int*bound,int x,int level=0);
 D bool held(int key);
 D void separate(int ty,int x);
 D __noinline__ void partCopy(int ty,int x);
 D void part(bool kept,int ty,int x,int own);
 // After a choice: kept tells whether an arm was a constant, or a part of one.
 D void lend(bool kept){if(kept)lent=h->no;}
 // visit() may not keep a flag over a branch: each of its registers costs 8 bytes in every level. So it waits as -1 in
 // the jump behind the branch, which has no target yet, until land() gives it one.
 D int lentMark(){return -int(lent==h->no);}
 D void land(int jump){bool kept=h->ir[jump].a<0;patch(jump);lend(kept);}
 D bool separable(int ty);
 D void copier(int ty,int x,bool checked=false);
 D void copyable(Decl&target,const int*args,int x);
 D void apply(int trait,int slot,int ty,int count,int x,int level=0,int params=0);
 D int traitMethod(int ty,int name);
 D __noinline__ int boundReceiver(int name);
 D __noinline__ int traitCall(int sig,int x,int&args,int receiver,int ty,int want,bool handled,int target=0);
 D int name(int x,int ty,int ref=Alias){
 int id=-1;if(!copied(ty))h->owns=1;
 if(reuse>=0)for(int j=reuse;j<live;j++)if(same(x,h->locals[scope[j]].name))id=scope[j];
 if(id>=0&&h->locals[id].ty!=ty)fail(4,x);
 if(id<0)id=bind(x,ty,ref);
 emit(Store,id);return id+1;}
 // Matches one component of the record in local id. Its value is loaded only when used.
 // In a loop over `mut` each name is the address of its part. What lies behind a view is read only.
 D int part(int id,int slot,bool view){
 int ref=h->locals[id].ref;if(ref==ByAddress&&view)ref=ReadName;
 load(id);emit(ref==ByAddress?FieldAddr:Field,slot);return ref==ByAddress||ref==ReadName?ref:Alias;}
 // Ends before pattern() goes deeper, so that no level keeps its values: names part `slot` of local id for a pattern j
 // that is only a name, or a field without a pattern, and returns -1. For any other the local that holds the part.
 D __noinline__ int namedPart(int j,int id,int slot,int ty,bool view){
 const int op=node(j).op;if(op==PatWild)return -1;
 const int ref=part(id,slot,view);
 if(op==PatField||(op==PatBind&&known(node(j))<0)){node(j).b=name(node(j).pos,ty,ref);return -1;}
 const int in=bind(-1,ty,ref==Alias?0:ref);emit(Store,in);return in;}
// The same for a field of a variant that stands without a pattern.
 D __noinline__ void namedField(int q,int id,int slot,int ty){emit(Load,id);emit(Field,slot);node(q).b=name(node(q).pos,ty);}
 D void component(int j,int id,int slot,int ty,int&miss,bool view=false){
 const int in=namedPart(j,id,slot,ty,view);if(in>=0)pattern(j,in,ty,miss);}
 // Whether an entry of the list before q has the name of q.
 D __noinline__ bool repeated(int list,int q){
 for(;list!=q;list=node(list).next)if(same(node(list).pos,node(q).pos))return true;
 return false;}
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
 int args[MaxFields]={},decl=nominal(ty,args);U seen=0;node(j).ty=ty; // for the ownership pass
 if(decl<0||d[decl].tag!=Struct||!patternType(x,decl)){fail(4,x);break;}
 if(closed(decl)){fail(10,x);break;}
 for(int q=v.a;q&&!r->error;q=node(q).next){
 int slot=field(ty,node(q).pos,Struct);if(slot<0)break;
 if(slot<64?seen>>slot&1:repeated(v.a,q))fail(4,node(q).pos);if(slot<64)seen|=1ull<<slot;
 int of=types.subst(d[decl].types[slot],args);
 component(node(q).a?node(q).a:q,id,slot,of,miss,viewField(d[decl],slot));}
 break;}
 case PatVariant:{
 int args[MaxFields]={},decl=nominal(ty,args),tag=field(ty,x,Enum);if(tag<0)break;
 Decl&e=d[decl];node(j).ty=ty;
 if(v.b>=0&&!patternType(v.b,decl)){fail(4,v.b);break;}
 if(!sure){emit(Load,id);if(e.arity)emit(Field,0);emit(Push,0,tag);emit(Eq,U64);miss=emit(Zero,miss);}
 int n=0,width=e.width(tag);U seen=0;
 for(int q=v.a;q&&!r->error;q=node(q).next){
 int slot=v.c&2?label(e,tag,node(q).pos):n;
 if(slot<0||slot>=width||seen>>slot&1){fail(4,node(q).pos);break;}
 seen|=1ull<<slot;n++;
 int of=types.subst(e.params[e.types[tag]+slot],args),sub=v.c&2?node(q).a:q;
 if(sub)component(sub,id,slot+1,of,miss);else namedField(q,id,slot+1,of);}
 break;}
 default:fail(4,x);}
 depth--;}
 // Plain enums stay immediate. Payload enums have one uniform heap
 // representation, even for variants with no fields: [tag, values...].
 // call: 0 no payload, 1 by position, 2 by field name.
 // A variant of a type that can hold a linear value calls for the ownership pass, also when this one is empty.
 D int variant(int ty,int name,int args,int call,int want=0){
 int made=variantValue(ty,name,args,call,want);
 if(made>=Named&&!h->owns&&owes(made))h->owns=1;
 return made;}
 D int variantValue(int ty,int name,int args,int call,int want){
 int decl=nominal(ty);
 if(decl>=0&&d[decl].generics>2)return payload<MaxFields>(ty,name,args,call,want);
 if(call||decl<0||d[decl].generics||d[decl].tag!=Enum)return payload<2>(ty,name,args,call,want);
 int tag=field(ty,name,Enum);if(tag<0)return Bottom;
 if(d[decl].width(tag))return payload<2>(ty,name,args,call,want); // every field has a default, or it is an error
 emit(Push,0,tag);if(d[decl].arity)emit(Pack,1);return decl+Named;}
 // Named values arrive in source order. As in wide(), reserve their destinations
 // before lowering any expression, so nested calls cannot split the local range.
 D __noinline__ int widePayload(int decl,int tag,int name,int args,int call,int*bound){
 Decl&e=d[decl];int count=e.width(tag),offset=e.types[tag],first=h->nl,n=0;
 bool named=call!=1;U seen=0;
 static_assert(MaxPayload<=64);
 if(named){
 if(count>h->names-first){fail(ShortBody,name);return Bottom;}
 for(int k=0;k<count;k++)hidden(U64);}
 emit(Push,0,tag);pending++;
 for(int z=args;z&&!r->error;z=node(z).next){
 if(n>=count){fail(4,name);return Bottom;}
 int slot=n,value=z;
 if(named){
 slot=label(e,tag,node(z).pos);value=node(z).a;
 if(slot<0||seen>>slot&1){fail(4,node(z).pos);return Bottom;}
 seen|=1ull<<slot;}
 argument(value,e.params[offset+slot],bound,e.generics);
 if(named){emit(Store,first+slot);pending--;}
 n++;}
 if(named&&e.optional&&n<count){
 int start=1;
 for(int word=0;word<offset+count&&!r->error;word++){
 int end=e.types[e.count+word];if(!end)continue;
 if(word>=offset&&!(seen>>(word-offset)&1)){
 int z=fetch(decl,start,end);if(!z)return Bottom;
 argument(z,e.params[word],bound,e.generics);
 emit(Store,first+word-offset);pending--;n++;}
 start=end+1;}}
 if(r->error)return Bottom;
 if(n!=count){fail(4,name);return Bottom;}
 if(named)for(int k=0;k<count;k++){emit(Load,first+k);pending++;}
 emit(Pack,count+1);
 if(!named)refer(decl);
 return instance(decl,bound,name);}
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
 if(count>MaxFields)return widePayload(decl,tag,name,args,call,bound);
 // n is zero-based when writing a four-bit slot, including the last of 16.
 static_assert(4*(MaxFields-1)<64);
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
 // Plain T has no child types. An explicit or previously inferred T
 // already has exactly the type that subst would return.
 int known=param(ty)?bound[ty-Param]:ty;
 bool unknown=ty<Composite?param(ty)&&!known:open(ty,bound);
 if(node(j).op==Closure&&unknown){inferClosure(j,ty,bound);return;}
 // A plain T is no function type. Asked here, since most arguments of a generic call are one and would pay for the call.
 if(unknown&&ty>=Composite&&(node(j).op==Var||node(j).op==Member))unknown=!inferFunction(j,ty,bound);
 // An inferred options literal needs the record name even when its fields
 // must determine the type arguments. Leave the outer unification to infer.
 if(unknown&&node(j).op==Build&&node(j).c==-1&&types.kind(ty)==Instance)
 node(j).c=-2-nominal(ty);
 int want=unknown?0:ty<Composite?known:types.subst(ty,bound);
 int got=take?consume(j,want):lower(j,want);
 if(unknown){
 int elem=loanElement(ty,got);
 if(Node&u=node(j);elem&&types.isArray(got)&&(u.op==Var||u.op==Member||u.op==Index)){u.c|=Viewed;h->owns=1;} // as where the type is known
 if(elem?!types.unify(types.a(ty),elem,bound):!types.unify(ty,got,bound))fail(4,node(j).pos);if(node(j).op==Mut)coercePlace(ty,got);else coerce(ty,got);}}
// The type of a function given by its name settles the parameters in ty. A local hides the function.
 D __noinline__ bool inferFunction(int j,int ty,int*bound){
 int fn=types.kind(ty)==Failing?types.a(ty):ty,from=j;if(!types.isFn(fn))return false;
 while(node(from).op==Member)from=node(from).a;
 if(node(from).op!=Var||local(node(from).pos))return false;
 int f=functionNamed(j);if(f<0||d[f].generics||d[f].owner>=0)return false;
 if(!types.unify(fn,functionType(d[f],types.kind(fn)),bound))fail(4,node(j).pos);
 return !open(ty,bound);}
 D __noinline__ void inferClosure(int j,int ty,int*bound){
 int kind=types.kind(ty),fn=kind==Failing?types.a(ty):ty;
 if(!types.isFn(fn)||open(types.a(fn),bound)){fail(4,node(j).pos);return;}
 int base=pending,got=closure(node(j),types.subst(types.a(fn),bound),0,kind==Failing,kind==Failing?types.b(ty):(types.kind(fn)==BareFnOf?-1:0));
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
D int armValue(Lower&l,int j);
// `let .Some(x) = v` says that v is an Option where it ends in a short .Some(..). No other pattern names a type.
D __noinline__ void Lower::ofOption(int j,int level){
 if(level>32||stackLow(top))return;
 j=armValue(*this,j);if(!j)return;
 Node&v=node(j);
 if(v.op==Variant){if(!v.c)v.c=-1;return;}
 if(v.op==If){ofOption(v.b,level+1);ofOption(v.c,level+1);return;}
 if(v.op==Try&&v.c)ofOption(v.a,level+1);
 if(v.op==Match||(v.op==Try&&v.c))for(int z=v.b;z;z=node(z).next)ofOption(node(z).a,level+1);}
// A block that ends with a local gives the array of plain literals behind its `let` a type: { let t = [0; 8] .. t }.
D __noinline__ void Lower::tailArray(int j,int want){
 int last=j;while(node(last).next)last=node(last).next;
 if(node(last).op!=Var)return;
 for(int z=j;z!=last;z=node(z).next){
 Node&v=node(z);if(v.op!=Let||v.b||!same(v.pos,node(last).pos))continue;
 int op=node(v.a).op;if((op==Repeat||op==Vector)&&node(v.a).a&&bare(node(v.a).a))v.b=want;}}
// Initial values that need locals of their own, as p ?? q does, leave the n states of a loop apart. `continue`
// stores them by number, so they move to n locals in a row. lets: their nodes, at: the first one's place in the
// scope. Returns the first new local.
D __noinline__ int Lower::adjoin(int lets,int at,int n){
 int first=h->nl,z=lets;
 for(int k=0;k<n&&!r->error;k++){hidden(h->locals[scope[at+k]].ty);}
 if(r->error)return first;
 for(int k=0;k<n;k++,z=node(z).next){
 int from=scope[at+k],to=first+k;
 h->locals[to].weight=h->locals[from].weight;
 emit(Load,from);emit(Store,to);scope[at+k]=to;
 node(z).c=to+1;}
 return first;}
// The variable of one pass of a loop whose body writes it. It takes the place of the counter, local id, in
// the scope.
D __noinline__ void Lower::ownPass(int id){
 if(r->error)return;
 Local v=h->locals[id];live--;int own=bind(v.name,v.ty);emit(Load,id);emit(Store,own);}
// The comparison for an inclusive end of a loop, whose value was just made. A literal below the largest
// value of its type becomes the value after it, which costs a pass nothing.
D __noinline__ int Lower::upTo(int end,int ty){
 if(r->error||!integer(ty)||node(end).op!=Literal)return Le;
 int bits=8*widthOf(ty);U most=isSigned(ty)?(1ull<<(bits-1))-1:bits==64?~0ull:(1ull<<bits)-1;
 Op&u=h->ir[h->no-1];if(u.op!=Push||u.val==most)return Le;
 emit(Push,0,1);emit('+',ty);return '<';}
// A while, apart from a for: each value of a for that it kept as well would cost every nested loop 4 bytes of stack.
D __noinline__ int Lower::whiles(Node&v){
 LoopScope scopeHere{-1,-1,pending,live};LoopScope*outer=loop;
 int mark=heapMark(),start=h->no;
 lower(v.a,Bool);
 int z=emit(Zero,-1,v.a);pending=scopeHere.base;loop=&scopeHere;
 lower(v.b,Bottom);emit(Drop);loop=outer;
 patchChain(scopeHere.continues);repeat(start,mark);patchChain(z);
 patchChain(scopeHere.exits);emit(Push);live=scopeHere.live;return Unit;}
D __noinline__ int Lower::loops(Node&v){
 // c is negative if the body writes the variable: one more value kept over the calls would cost nesting depth.
 int x=v.pos,a=v.a,b=v.b,c=v.ty?-v.c:v.c,other=orElse;orElse=0;
 LoopScope scopeHere{-1,-1,pending,live};LoopScope*outer=loop;
 int old=live,id=0,limit=0;
 if(other){scopeHere.result=hidden(U64);scopeHere.ty=orWant;}
 int over=U64,less='<';
 int end=node(b).op==Upto?node(b).a:b;
 if(bare(a)&&!bare(end)){ // the end decides the type of the start
 over=lower(end);if(!integer(over))fail(4,x);if(end!=b)less=Le;
 lower(a,over);limit=hidden(over);id=bind(x,over);emit(Store,id);emit(Store,limit);} // a literal has no effects
 else{
 over=lower(a,bare(a)?U64:0);if(!integer(over))fail(4,x);
 lower(end,over);if(end!=b)less=upTo(end,over);limit=hidden(over);id=bind(x,over);emit(Store,limit);emit(Store,id);}
 int mark=heapMark(),start=h->no;
 emit(Load,id);emit(Load,limit);emit(less,over);
 int z=emit(Zero,-1);pending=scopeHere.base;loop=&scopeHere;
 if(c<0){c=-c;ownPass(id);}
 lower(c,Bottom);emit(Drop);loop=outer;
 patchChain(scopeHere.continues);
 // An inclusive end may be the largest value of its type, so the loop ends before it counts past it,
 // and what the last pass allocated is released before that.
 if(!r->error&&h->ir[start+2].op==Le){
 if(mark>=0)emit(HeapReset,mark);
 mark=-1;
 int last=emit(Load,id);emit(Load,h->ir[start+1].a);emit('<',over);emit(Zero,z);z=last+3;start+=4;}
 emit(Load,id);emit(Push,0,1);emit('+',over);emit(Store,id);
 repeat(start,mark);patchChain(z);return ended(scopeHere,old,other);}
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
 if(c<0)from=Named+OptionItem; // see ofOption
 else if(c)from=node(c).op==TypeName?node(c).a:node(c).next?applied(head(c),node(c).next,x):Named+head(c);
 int decl=nominal(from);
 // .f(..) also calls the function f that the expected type declares, before a variant of that name.
 if(!c&&b==1&&decl>=0){
 int f=method(decl,x);
 if(f>=0&&d[f].tag==Fn){
 bool handled=accept,outer=passing;accept=false;passing=true;
 v.op=Call;v.b=0;
 if(d[f].optional)supply(f,v.a,0);
 targetCall={f,x,v.a,-1,0,0,want,handled};int ty=invoke();
 v.c=f+1;passing=outer;return ty;}}
 if(decl<0||d[decl].tag!=Enum){fail(4,x);return Bottom;}
 return variant(from,x,a,b,want);}
D __noinline__ int Lower::slicing(Node&v){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 int src=lower(a);
 if(under(src)==Str){
  int old=live,xs=bind(-1,Str);emit(Store,xs);emit(Load,xs);
  if(b)index(b);else{emit(Push);pending++;}
  if(c)index(c);else{emit(Load,xs);emit(Length);}
  emit(RtOp,RtStrSlice);live=old;return Str;}
 int list=collectionType(*this,src),ty=types.elem(list),old=live;if(!ty)fail(4,x);
 coerce(types.slice(ty),list);list=types.slice(ty);
 int xs=bind(-1,list);emit(Store,xs);emit(Load,xs);
 if(b)index(b);else {emit(Push);pending++;}
 if(c)index(c);else{emit(Load,xs);emit(BufOp,BufLen);}
 emit(BufOp,BufSlice);live=old;return list;}
D __noinline__ int Lower::pathMember(int a,int x,int want,int own){
 if(node(a).op==TypeName)return variant(node(a).a,x,0,0,want);
 int j=node(a).op==Var||node(a).op==Member?head(a):-1;
 if(j>=0&&d[j].tag==Fn)j=-1; // the namespace of that name is meant, see call()
 if(j>=0){int k=method(j,x);if(k>=0&&d[k].tag==Const)return constant(k,own);}
 if(j>=0&&d[j].tag==Enum)return variant(j+Named,x,0,false,want);
 if(j==-1&&(node(a).op==Var||node(a).op==Member)){
 Path q;if(dotted(a,q)){int k=q.find(*this,x);
 if(k>=0&&d[k].tag==Const)return constant(k,own);
 if(k>=0&&d[k].tag==Fn&&d[k].owner<0)return functionValue(k,x,want);}}
 return 0;}
// Reads member x of the value of type ty on the stack.
D __noinline__ int Lower::pick(int ty,int x,int own){
 int slot=0;bool kept=lent==h->no;
 if((ty==Str||types.elem(ty))&&eq(x,"len")){length(ty);return U64;}
 ty=select(ty,x,slot);emit(Field,slot);part(kept,ty,x,own);given(ty,own);refer(slot);return ty;}
// For indexed inputs require Copy. For a result require that no view
// or function can escape. Owned str has immutable bytes. Lists are safe
// only if their elements are safe. An incomplete walk never proves safety.
// Replace the indexed check with Lower::copyable and setCopy when slice
// copying lands. Visit each distinct type once, including immutable payloads. Walking the
// expanded tree would double the work at each level of a pair of pairs.
D __noinline__ bool Lower::safeArgumentType(int ty,bool indexed){
 int work[32],n=0;
 auto add=[&](int q){
 if(!indexed)q=under(q);
 if(q<Named)return indexed?(param(q)?whole(q):scalarType(q)):
 integer(q)||floating(q)||q==Unit||q==Bool||q==Str;
 for(int i=0;i<n;i++)if(work[i]==q)return true;
 if(n==32){if(indexed)fail(8,self->name);return false;}
 work[n++]=q;return true;};
 if(!add(ty))return false;
 for(int i=0;i<n;i++){
 int q=work[i],k=types.kind(q);
 if(k==SimdOf)continue;
 if(k==ResultOf||k==OptionOf||k==ArrayOf||(!indexed&&k==BufOf)){
 if(!add(types.a(q))||(k==ResultOf&&!add(types.b(q))))return false;
 continue;}
 if(k==TupleOf){
 for(int t=types.a(q);t;t=types.b(t))if(!add(types.a(t)))return false;
 continue;}
 int decl=nominal(q);
 if(decl<0||(indexed&&!(d[decl].flags&Copied))||d[decl].flags&Linear||d[decl].views)return false;
 bool variant=d[decl].tag==Enum;
 if(!variant&&d[decl].tag!=Struct)return false;
 for(int j=0;j<(variant?d[decl].arity:d[decl].count);j++){
 int field=variant?d[decl].params[j]:d[decl].types[j];
 if(!add(k==Instance?instantiate(field,q):field))return false;}}
 return true;}
D __noinline__ bool Lower::canChange(int dest,int later,const int*bound,bool choice){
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
 while(node(z).op==Block&&node(z).a&&!node(node(z).a).next)z=node(z).a;
 while(node(z).op==Member||node(z).op==Index){
 if(node(z).op==Index&&!simple(node(z).b)){possible=true;break;}
 z=node(z).a;}
 possible=possible||!simple(z);}
 // A mut formal (including a receiver) already counts as a writer.
 // Only a choice needs the additional result check on a read-only call.
 if(!possible&&choice){
 if(dest>=0){
 Decl&f=d[dest];
 possible=(f.views>>ViewHeld)||!safeArgumentType(bound?types.subst(f.ret,bound):f.ret,false);}
 else if(dest<=-Composite)possible=!safeArgumentType(types.b(-dest),false);}
 return possible;}
 return true;}

// Follow only value-producing edges. A block ending in a place by
// itself is a borrow, not a choice. Move and fresh expressions stop here.
D int armValue(Lower&l,int j){
 while(j&&l.node(j).op==Block){
 j=l.node(j).a;
 while(j&&l.node(j).next)j=l.node(j).next;}
 return j;}
D __noinline__ void Lower::chooseArgument(int j,int dest,int later,const int*bound){
 // A field of a choice is a part of the value that was chosen, so its arms are copied as well.
 while((j=armValue(*this,j))&&node(j).op==Member)j=node(j).a;
 if(!j)return;
 int op=node(j).op;
 if((op==If||op==Match||op==Default)&&canChange(dest,later,bound,true))node(j).ty=ChosenArm;}
D __noinline__ void Lower::markArms(Node&v){
 auto samePlace=[&](int a,int b){
 while(a&&b&&node(a).op==Member&&node(b).op==Member){
 if(!same(node(a).pos,node(b).pos))return false;
 a=node(a).a;b=node(b).a;}
 return a&&b&&node(a).op==Var&&node(b).op==Var&&same(node(a).pos,node(b).pos);};
 auto mark=[&](int z){
 if(!z)return;
 int k=node(z).op;
 if(k==Var||k==Member||k==Index||k==If||k==Match||k==Default)node(z).ty=k==If||k==Match?InnerArm:ChosenArm;};
 bool inner=v.ty==InnerArm; // another arm may lie elsewhere, so the same place is copied too
 if(v.op==Default){
 int op=node(v.a).op;
 if(op==Var||op==Member||op==Index)v.ty=ChosenArm;
 else v.ty=0;
 mark(armValue(*this,v.b));return;}
 v.ty=0;
 if(v.op==If){
 int a=armValue(*this,v.b),b=armValue(*this,v.c);
 if(!a||!b||(!inner&&samePlace(a,b)))return;
 auto leaves=[&](int z){int op=node(z).op;return op==Return||op==Break||op==Continue||op==Fail;};
 if(leaves(a)||leaves(b))return;
 mark(a);mark(b);return;}
 if(!v.b)return;
 int first=armValue(*this,node(v.b).a);
 for(int z=node(v.b).next;z;z=node(z).next)if(inner||!samePlace(first,armValue(*this,node(z).a))){
 for(int p=v.b;p;p=node(p).next)mark(armValue(*this,node(p).a));
 return;}}
// The argument is still on top of the stack. Save it before a later
// expression or a borrowed writer can change its source. dest is a
// declaration, -1 for a service, -2 for comparison, or a negated FnOf.
// A function value by itself cannot capture a mutable alias of the list:
// the caller would have to lend it twice.
D __noinline__ void Lower::isolateRead(int j,int dest,int later,const int*bound){
 if(r->error)return;
 // Plain and function-value calls have already coerced the node to
 // the formal type. Receivers and inference check slice formals at the
 // call site, since their node can still carry the source array type.
 int ty=node(j).ty;
 if(!whole(ty))return;
 // A one-expression block preserves its place. A choice or the
 // result of a sequence is a value, even when it selects a plain field.
 for(;;){
 if(node(j).op==Member){j=node(j).a;continue;}
 if(node(j).op==Block&&node(j).a&&!node(node(j).a).next){j=node(j).a;continue;}
 break;}
 int op=node(j).op;
 if(op!=Index&&op!=If&&op!=Match&&op!=Default&&op!=Block)return;
 if(!canChange(dest,later,bound,op!=Index))return;
 // A branch can yield a plain record without a Copy bound. Only
 // duplicate records whose storage has no owned buffers or views.
 if(op==Index?safeArgumentType(ty,true):param(ty)||clonable(*this,ty))duplicate(ty);}
D __noinline__ int Lower::lowerCall(int dest,int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);int x=v.pos,base=pending,n=0;
 if(++depth>200||stackLow(top)){fail(8,x);return Bottom;}
 bool handled=accept;accept=false;owning=0;
 want=want==Bottom?0:want?settle(want):0;
 Decl&f=d[dest];bool runtime=f.space==StdRuntimeSpace;
 if(runtime|(f.optional!=0)){if(runtime)checkForward(f,v.a,x);if(f.optional)supply(dest,v.a,0);}
 if(((f.io&~self->io)!=0)|((f.fails!=0)&!handled))fail(9,x);
 int argBase=h->no;bool outer=passing;passing=true;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 if(n>=f.count){fail(4,x);break;}
 int op=node(z).op;bool mut=f.muts>>n&1,moves=f.moves>>n&1;if(mut)h->owns=1;
 if((mut!=(op==Mut))|((op==Move)&!moves))fail(4,node(z).pos);
 direct=(op==Closure)|(op==Move);owning=moves;if(owning&&types.isSlice(f.types[n]))handed(z,f.types[n]);else{if(!owning)prepare(z,dest);lower(z,f.types[n]);}
 if(!(f.moves>>n&1))readArgument(z,dest);
 n++;owning=0;}
 passing=outer;if(n!=f.count)fail(4,x);
 if((f.rules!=0)|(f.needs>0)){
 if(f.rules&&!r->error&&f.count>0&&h->no==argBase+f.count)checkRequires(dest,x,argBase);
 for(int q=0;q<f.needs;q++)authority(f.need[q],x);}
 emit(Invoke,dest,n+f.needs);if(f.fallible)emit(PushError);
 raised=f.fails;if((f.ret>=Named)|(f.views>>ViewHeld!=0))h->owns=1;
 int ty=settle(f.ret);depth--;direct=false;pending=base+1;v.c=dest+1;
 if(want&&want!=ty){want=agreed(want,ty,false);if(want<0){if(!besideNumber(j,ty))fail(4,x);}else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
// A number that a deriver wrote, its value and type already in the node. Apart, as no other literal comes here.
D __noinline__ int Lower::chosenNumber(Node&v){emit(Push,0,U(unsigned(v.a))|(U(unsigned(v.b))<<32));return v.c;}
D __noinline__ int Lower::lowerLeaf(int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);direct=false;bool number=v.op==Literal;int x=v.pos;
 if(depth>=200||stackLow(top)){fail(8,x);return Bottom;}
 int base=pending,own=max(owning,0),ty;owning=0;
 want=want==Bottom?0:want?settle(want):0;
 if(number){
 if(v.c)ty=chosenNumber(v);
 else ty=lowerData(x,loose(want)?0:under(want));}
 else{
 int id=seek(x);
 if(id<0)ty=distant(v,loose(want)?0:want,own);
 else{
 load(id);v.b=id+1;Local&l=h->locals[id];ty=settle(l.ty);given(ty,own);
 if((own==1)|(l.ref!=0)|(l.weight<0))owned(ty,own);} // a dying local gives its record away
 if(v.ty==ChosenArm&&(id>=0||lent!=~h->no))cloneArm(ty,x);}
 ty=settle(ty);pending=base+1;
 if(want&&want!=ty){
 if(!number&&loanElement(want,ty)){v.c|=Viewed;h->owns=1;}
 want=agreed(want,ty,number);if(want<0){if(!besideNumber(j,ty))fail(4,x);}else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
// A name that is no local: a function, layer parameter or constant.
D __noinline__ int Lower::distant(Node&v,int want,int own){
 int x=v.pos,dest=find(x);if(dest>=0&&d[dest].tag==Fn&&d[dest].owner<0)return functionValue(dest,x,want);
 int ty=state(t[x].pos,t[x].len);if(!ty&&dest>=0&&d[dest].tag==Const)return constant(dest,own);
 if(!ty){fail(10,x);return Bottom;}
 // A local of its own lets the walk over owners see this use.
 if(!plainBits(ty)&&!r->error){int id=hidden(ty);h->locals[id].ref=LayerState;emit(Store,id);emit(Load,id);v.b=id+1;given(ty,own);}
 owned(ty,own);return ty;}
// Parser::branches emits consecutive If nodes, innermost first. For
// statements no result type has to flow down the chain. Save each open
// jump in the still untyped node so targetDead can still see its condition.
D __noinline__ int Lower::statementChain(int first){
 int j=first,names=live;
 for(;;){
 Node&v=node(j);
 lower(v.a,Bool);
 int z=emit(Zero,0,v.a);pending--;
 lower(v.b,Bottom);
 if(r->error)return Bottom;
 v.ty=emit(Jump,0,v.a);patch(z);pending--;live=names;
 if(r->error)return Bottom;
 if(v.c!=j-1||node(v.c).op!=If||(keeps()&&settled(v.c)))break;
 j--;}
 int ty=lower(node(j).c,Bottom);
 for(;j<=first&&!r->error;j++){
 Node&v=node(j);patch(v.ty);
 ty=v.ty=ty==Bottom&&node(v.b).ty==Bottom?Bottom:Unit;}
 return ty;}
// The branches of an if whose condition is on the stack, the second one first. Apart, so that this rare form takes no
// room in the frame that every level of an expression has.
D __noinline__ int Lower::elseFirst(Node&v,int own){
 int names=live;
 emit(Not);int z=emit(Zero);pending--;owning=own;
 int ty=lower(v.c);int end=emit(Jump,lentMark());patch(z);pending--;
 live=names;owning=own;lower(v.b,ty==Bottom?0:ty);land(end);return ty==Bottom?node(v.b).ty:ty;}
D __noinline__ int Lower::lowerTree(int j,int want){
 if(r->error)return Bottom;
 Node&v=node(j);
 if((v.op==If||v.op==Match)&&keeps()&&settled(j))return lower(j,want);
 bool argument=direct;direct=false;
 if(++depth>200||stackLow(top)){fail(8,v.pos);return Bottom;}
 // Every expression leaves one operand on fallthrough. A loop exit
 // must discard any partially evaluated call, binary or aggregate.
 int base=pending,own=max(owning,0);owning=0;
 // A want of Bottom means nobody uses the value. The branches of v may then differ in type.
 // Most statements are none of the three, so one joined test tells them apart.
 if(want==Bottom){
 if(!((v.op==If)|(v.op==Match)|(v.op==Block)))want=0;
 else if(v.op==If&&!own&&node(v.c).op==If){
 int result=statementChain(j);depth--;pending=base+1;return result;}
 }else if(want)want=settle(want);
 int ty=settle(visit(v,loose(want)?0:v.op==Neg?under(want):want,own,argument));depth--;
 pending=base+1;
 if(owning<0){if(v.op==Member||v.op==Call)v.c=-owning;owning=0;}
 if(want&&want!=Bottom&&want!=ty){
 if((v.op==Member||v.op==Index)&&loanElement(want,ty)){v.c|=Viewed;h->owns=1;}
 want=agreed(want,ty,v.op==Neg&&node(v.a).op==Literal);if(want<0){if(!besideNumber(j,ty))fail(4,v.pos);}else if(ty!=Bottom)ty=want;}
 v.ty=ty;return ty;}
D __forceinline__ int Lower::visit(Node&v,int want,int own,bool argument){
 // Read again after a recursive call: a copy would lie on the stack of every level.
 int&x=v.pos,&a=v.a,&b=v.b,&c=v.c,&op=v.op;
 switch(op){
 case Empty:emit(Push);return Unit;
 case Part:{
 int form=k(x)==Text?t[x].mate:s[t[x].pos]=='b'?2:s[t[x].pos]=='c'?3:0;
 if(form==2)return byteString(x,want);
 if(form==3)return cString(x);
 part(v);return Str;}
 // Numbers, bool and str come first: they are common, and nothing about them needs a check.
 case Show:{int ty=lower(a);if(shown(ty))show(ty,x);else showPiece(v,ty,true);return Str;}
 case Cat:lower(a,Str);if(node(b).op==Show){
 int ty=lower(node(b).a);node(b).ty=Str;
 if(shown(ty)){show(ty,node(b).pos);emit(Cat);}else showPiece(node(b),ty,false);}
 else if(node(b).op==Part&&t[node(b).pos].mate<2)joinPart(node(b));
 else{lower(b,Str);emit(Cat);}return Str;
 case Block:{
 int old=live,ty=Unit;if(!a)emit(Push);else if(types.isArray(want))tailArray(a,want);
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
 int names=live,ty=consume(a,b),lt=b?b:ty;live=names;
 if(types.isClosure(lt))fail(4,x);
 if(!b&&types.kind(ty)==BareFnOf&&function(a))fail(5,x); // a function by its name needs a written type here
 int id=bind(x,lt);v.c=id+1;emit(Store,id);emit(Push);return Unit;}
 case Assign:{
 int id=lookup(x),kind=h->locals[id].ref;if(!writableLocal(id,kind))fail(4,x);
 if(thunk||passing)h->owns=1; // a view may stand beside this closure or block
 bool ref=kind==ByAddress;if(ref){emit(Load,id);pending++;}
 consume(a,h->locals[id].ty);if(ref)emit(StoreInd,h->locals[id].ty);else emit(Store,id);
 v.c=id+1;emit(Push);return Unit;}
 // Keep the argument flag live across recursion only for moves and closures.
 case Move:{
 owning=1;int ty=lower(a,want);
 if(!(argument&&node(a).op==Var&&scalarType(settle(ty))))h->owns=1;
 return ty;}
 case Closure:{
 int ty=extended(v,want,own);
 if(!argument&&captures)fail(4,x);
 return ty;}
 case Return:consume(a,thunk?thunk->ret:self->ret,2);finish();return Bottom;
 case If:{
 prepareArms(v,want,own);
 int names=live;
 lower(a,Bool);
 if(!want&&c&&live==names&&hollow(b)&&!hollow(c)){ // the other branch first, which gives the list its type
 return elseFirst(v,own);}
 int z=emit(Zero,0,a);pending--;owning=own;
 // Both unpatched edges carry the condition for targetDead().
 int ty=lower(b,want);int end=emit(Jump,lentMark(),a);patch(z);pending--;
 live=names;owning=own;
 int other=lower(c,ty==Bottom||want==Bottom?want:ty);land(end);
 if(want==Bottom)return ty==Bottom&&other==Bottom?Bottom:Unit;
 return ty==Bottom?other:ty;}
 case Match:prepareArms(v,want,own);return match(v,want,own);
 case Break:case Continue:return leaveLoop(v);
 case While:return whiles(v);
 case For:return loops(v);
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
 if(node(root).op==TypeName||(node(root).op==Var&&!local(node(root).pos))){int ty=pathMember(a,x,want,own);if(ty)return armPlace(v,ty);}
 return armPlace(v,pick(under(lower(a)),x,own));}
 case TaskTimeout:return taskTimeout(v,want,own);
 case TaskScope:return taskScope(v,want,own);
 case TaskFork:return scopedFork(v,want);
 case Provide:return lowerGive(x,a,b,want,own);
 case Fail:return failure(v);
 case Propagate:return propagate(v,want,own);
 case Default:prepareArms(v,want,own);return fallback(v,want,own);
 case Try:return attemptBlock(v,want,own);
 case Defer:return defer(v);
 case Call:case CallOf:{bool outer=passing;passing=true;int ty=callExpression(v,want);passing=outer;return ty;}
 case Vector:{
 if(int elem=types.kind(want)==Instance?vecElement(*this,want):!a&&types.isSlice(want)?-1:0)return vecLiteral(*this,a,want,elem);
 int ty=types.elem(want),n=0;
 for(int z=a;z&&!r->error;z=node(z).next){ty=consume(z,ty);n++;}
 int result=types.array(ty,n);if(!result||types.isClosure(ty)||(!n&&!types.isArray(want)))fail(4,x);emit(Pack,n);return result;}
 case Index:{
 int list=lower(a);if(lent==h->no)c|=LentList;list=collectionType(*this,list);int ty=types.kind(list)==BufOf?types.a(list):types.elem(list);if(!ty)fail(4,x);index(b);at(list);bool kept=c&LentList;c&=~LentList;part(kept,ty,x,own);given(ty,own);return armPlace(v,ty);}
 case And:case Or:{
 lower(a,Bool);if(op==Or)emit(Not);int z=emit(Zero,0,op==And?a:0);pending--;lower(b,Bool);int end=emit(Jump);patch(z);emit(Push,0,op==Or);patch(end);return Bool;}
 case Build:{
 // A negative result encodes the generic declaration. Release build's
 // frame before allocating type bindings and descending into fields.
 int ty=build(v,want);
 return ty<0?buildGeneric(v,want,~ty):ty;}
 case Tuple:return tuple(v,want);
 case DivCandidate:case RemCandidate:
 case Upto:case Typed:case Assert:case Repeat:case Span:case Is:case LetPat:case Set:case Loop:case Gather:case Grow:case Mut:case Elsewhere:case Quote:
 return extended(v,want,own);
 default:return operation(v,want);
 }}
#include "lower_simd.cuh"
template<class L> D __noinline__ int projectComparison(L&,int,int,int,int,int&);
D __noinline__ bool unorderedValue(Lower&,int,int,int);
// A function gets few locals for its length. This gives back those from low on, unless a closure reads one, and returns
// how many were in use at most.
D __noinline__ int vacate(Lower&l,int low,int peak){
 Function&h=*l.h;
 if(h.nl>peak)peak=h.nl;
 int j=low;while(j<h.nl&&(l.thunk||h.locals[j].weight>=0))j++;
 if(j==h.nl)h.nl=low;
 return peak;}
// Unlike explicit Ord.cmp, relational operators return false on an
// unordered operand. Preserve the evaluated values across both calls.
D __noinline__ void relational(Lower&l,int ty,int x,int op){
 int old=l.live,skip=-1,level=0,peak=0;
 if(ty>=Named)ty=projectComparison(l,ty,x,OrdTrait,DeriveOrd,level);
 if(l.r->error)return;
 if(!integer(ty)&&ty!=Str&&ty!=Bool&&ty!=Unit){
   int right=l.bind(-1,ty),left=l.bind(-1,ty);
   l.emit(Store,right);l.emit(Store,left);
   for(int j=0;j<2;j++){
     int start=l.emit(Load,j?right:left);
     if(unorderedValue(l,ty,x,level)){l.emit(Not);skip=l.emit(Zero,skip);}else l.h->no=start;
     peak=vacate(l,left+1,peak);
   }
   l.emit(Load,left);l.emit(Load,right);l.live=old;
 }
 l.ordering(ty,x,level);if(l.h->nl<peak)l.h->nl=peak;
 l.emit(Push,0,op=='<'||op==Ge?0:2);
 l.emit(op=='<'||op=='>'?(int)Eq:(int)Ne,U64);
 if(skip>=0){
   int end=l.emit(Jump);l.patchChain(skip);l.emit(Push);l.patch(end);
 }
}
// Widen a non-matching unsigned shift count to match ty (called only when rty != ty).
D __noinline__ void Lower::widenShift(int rty,int ty,int x){
 if(r->error||rty==Bottom)return;
 int w=ty;
 if(agree(w,rty))return;
 rty=under(settle(rty));
 if(integer(rty)&&!isSigned(rty)&&widthOf(rty)<=widthOf(ty)){if(rty!=ty)emit(Convert,rty,ty);}
 else fail(4,x);}
// Lowers j, the count of a shift of a ty. An unsigned value takes a count of any unsigned type up to its own width.
D __noinline__ int Lower::shiftCount(int j,int ty,int x){
 int to=under(ty);bool widen=integer(to)&&!isSigned(to)&&!bare(j);
 int from=under(lower(j,widen?0:ty));
 if(widen&&from!=to&&types.kind(from)!=SimdOf)widenShift(from,to,x);
 return from;}
D __noinline__ int Lower::unary(Node&v,int want){
 int&x=v.pos,&a=v.a,&op=v.op;
 if(op==Neg){
 if(node(a).op==Literal)return lowerData(node(a).pos,want,true);
 int ty=under(lower(a,want));
 if(types.kind(ty)==SimdOf)return simdOperation(*this,Neg,ty,0,x);
 if(!isSigned(ty)&&!floating(ty)&&!loose(ty))fail(4,x);arithmetic(Neg,ty);return ty;}
 if(op=='~'){int ty=under(lower(a,want));if(types.kind(ty)==SimdOf)return simdOperation(*this,'~',ty,0,x);if(!integer(ty))fail(4,x);emit('~',ty);return ty;}
 int ty=under(lower(a));if(types.kind(ty)==SimdOf)return simdOperation(*this,Not,ty,0,x);if(ty!=Bool&&ty!=Bottom)fail(4,x);emit(Not);return Bool;}
// Arithmetic, bitwise operations and comparisons. Inlined into lowerTree(), so only what most operators need stands here.
D __forceinline__ int Lower::operation(Node&v,int want){
 int&x=v.pos,&a=v.a,&op=v.op;
 if(op==Neg||op=='~'||op==Not)return unary(v,want);
 bool cmp=op==Eq||op==Ne||op==Le||op==Ge||op=='<'||op=='>';
 want=under(want);int hint=cmp||!number(want)?0:want,ty;
 if(!hint&&bare(a)&&!bare(v.b)){
 // Reserve the left operand until the right one has given it a type.
 int j=emit(Push);pending++;ty=under(lower(v.b));bool lanes=types.kind(ty)==SimdOf;
 int end=h->no,left=lanes?types.a(ty):ty;h->no=j;lower(a,left);h->no=end;
 if(lanes)return simdNumberLeft(*this,op,left,ty,x);}
 else{
  ty=under(lower(a,hint));
  if(types.kind(ty)==SimdOf)return simdOperation(*this,op,ty,v.b,x);
  if(cmp&&mayAlias(a))isolateRead(a,-2,v.b);
  // A number on the left of a vector applies to each lane.
  int rty=op==Num::Shl||op==Num::Shr?shiftCount(v.b,ty,x):under(lower(v.b,ty));
  if(rty!=ty&&types.kind(rty)==SimdOf)return simdNumberLeft(*this,op,ty,rty,x);}
 ty=under(settle(ty));
 bool bits=op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr;
 if(op==Eq||op==Ne){alike(ty,x);if(op==Ne)emit(Not);return Bool;}
 if(cmp&&!number(ty)&&!loose(ty)){
 relational(*this,ty,x,op);return Bool;}
 if(!loose(ty)&&(bits?!integer(ty):!number(ty)))fail(4,x);
 arithmetic(op,ty);return cmp?Bool:ty;}
#include "lower_numeric.cuh"
#include "lower_job.cuh"
#include "lower_intrinsic.cuh"
#include "lower_str.cuh"
#include "lower_clone.cuh"
#include "lower_show.cuh"
#include "lower_sys.cuh"
#include "lower_target.cuh"
#include "lower_extern.cuh"
#include "lower_quote.cuh"
// Copies nodes first to end of the defaults of declaration dest, see checkDefaults. Their links move
// by shift. Returns the last one, or 0.
D __noinline__ int Lower::fetch(int dest,int first,int end){
 Function&from=f[dest];int shift=h->nn+1-first,z=end+shift;
 if(z>=h->nodes){fail(ShortBody,self->name);return 0;}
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
// A view's built-in conversion takes precedence over any same-named
// method. An owned receiver falls through to ordinary method lookup.
D __noinline__ bool cloneView(Lower&l,int b,int receiver,int x){
 if(!l.viewed(b))return false;
 if(receiver==Str)return true;
 if(param(receiver))l.apply(CloneTrait,0,receiver,1,x);
 else if(!cloned(l,receiver,l.d[CloneTrait+1].name))l.fail(4,x);
 return true;}
// The trait operation that T.name(..) means for type ty of declaration dest, which has no method of that name:
// its Sig, -1 without one, or -2 if two traits offer it. A variant of that name comes first.
D __noinline__ int typeOperation(Lower&l,int dest,int ty,int name){
 int tag=l.d[dest].tag;if(tag!=Struct&&tag!=Enum&&tag!=Refined)return -1;
 if(tag==Enum&&memberOf(l,l.d[dest],name)>=0)return -1;
 return l.traitMethod(ty,name);}
// Whether a closure written for parameter q of f may fail although the type of q has no `fails E`. Blood splices an
// @inline function into its caller, so there such an error is one of the caller's.
D bool lets(Lower&l,Decl&f,int q){return f.flags&CallsBack&&!f.rules&&l.types.kind(f.types[q])==FnOf;}
// Here the callee is a function of its own. It hands on the error of its callback: what it has deferred still
// runs, but none of its own handlers sees the error. invoke() passes it to the handler around the call, and
// Own::escapes refuses callees that use the callback in another way.
D __noinline__ void calledBack(Lower&l){
 int old=l.live,err=l.bind(-1,U64);l.emit(PushError);l.emit(Store,err);
 l.emit(Load,err);int fine=l.emit(Zero);
 Handler*outer=l.handler;l.handler=nullptr;l.raise(err);l.handler=outer;
 l.patch(fine);l.live=old;}
D __noinline__ int Lower::call(Node&u,int want){
 // briefly takes a reference. Passing a copy puts the whole node on the stack.
 const Node&v=u;int x=v.pos,a=v.a,b=v.b;int&args=v.op==CallOf?u.b:u.a;
 bool handled=accept;accept=false;if(!want&&handled)want=expected;
 if(b==-1&&guard)fail(5,x);
 if(b==-1)return sysMethod(*this,v.c,x,a,handled);
 int explicitArgs=b<-1?-1-b:v.op==Call&&b>0?node(b).next:0;
 int brief=v.c>0?briefly(v):-1;
 int callee=-1;
 if(v.op==CallOf){int ty=consume(a,0);a=b;b=0;callee=bind(-1,ty);emit(Store,callee);pending--;}
 if(!b&&brief<0){
 int id=callee<0?seek(x):callee,ty=id<0?0:h->locals[id].ty,kind=types.kind(ty),fn=kind==Failing?types.a(ty):ty;
 if(id>=0){
 if(guard)fail(5,x);
 if(!types.isFn(fn)||kind==Failing&&!handled){fail(4,x);return Bottom;}
 int n=1,q=types.a(fn);
 for(int z=a;z&&!r->error;z=node(z).next){
 if(!q){fail(4,x);return Bottom;}
 bool mut=types.kind(q)==ConsMut;if(mut)h->owns=1;
 if(mut!=(node(z).op==Mut))fail(4,node(z).pos);
 if(types.kind(q)!=ConsMove)prepare(z,-fn);
 lower(z,types.a(q));if(types.kind(q)!=ConsMove)readArgument(z,-fn);
 q=types.b(q);n++;}
 if(q)fail(4,x);
 u.c=-types.a(fn); // Preserve the parameter conventions of an indirect call.
 load(id);emit(CallSlot,n,0);
 if(kind==Failing){emit(PushError);raised=types.b(ty);}
 else if(id<self->count&&!thunk&&!acting&&lets(*this,*self,id))calledBack(*this);
 return types.b(fn);}}
 if(b<0)b=0;
 // Before the dot: a service, a type, or the value a method works on.
 // Only these three forms can name a declaration or a namespace.
 int op=b?node(b).op:0;
 int dest=!b?(brief>=0?brief:find(x)):(op==Var||op==Member||op==TypeName)?head(b):-2,service=-1,receiver=0;
 // A constant has the methods of its value. A function has none, so the name before the dot is a namespace.
 if(b&&dest>=0&&(d[dest].tag==Const||d[dest].tag==Fn))dest=d[dest].tag==Const?-2:-1;
 if(!b&&dest>=0&&d[dest].tag==Const){fail(5,x);return Bottom;}
 if(explicitArgs&&dest>=0&&d[dest].tag==Refined){fail(4,x);return Bottom;}
 if(dest>=0&&d[dest].tag==Refined){
 int made=refined(dest,x,a,b);if(made)return made;}
 // T.method(args) chooses the dictionary for T without passing T as a value.
 if(b&&dest==-1&&node(b).op==Var&&(self->generics||self->owner>=0)){
 int ty=boundReceiver(node(b).pos);
 if(!ty&&self->owner>=0&&d[self->owner].tag==Trait&&eq(node(b).pos,"Self"))ty=SelfType; // in a default body
 if(ty){
 int sig=traitMethod(ty,x);
 if(sig<0||explicitArgs){fail(sig==-1?10:4,x);return Bottom;}
 u.c=sig+1;return traitCall(sig,x,args,0,0,want,handled,ty);}}
 if(b&&dest==-1){dest=pathOrValue(b,x);if(dest==-1){
 int e=node(b).op==Member?head(node(b).a):-1; // T.Variant.method(..) works on the value T.Variant
 for(int j=0;e>=0&&d[e].tag==Enum&&j<d[e].count;j++)if(same(d[e].fields[j],node(b).pos))dest=-2;
 if(dest==-1){fail(10,node(b).pos);return Bottom;}}
 if(dest>=0){b=0;
 if(d[dest].tag==Refined){if(explicitArgs){fail(4,x);return Bottom;}return refined(dest,x,a,0);}}}
 if(b&&dest>=0){
 if(d[dest].tag==Trait){
 // The one type argument in Trait.f<T>() is Self.
 if(explicitArgs&&(explicitArgs<0||node(explicitArgs).next)){fail(4,x);return Bottom;}
 int sig=::operation(*this,dest,x);if(sig<0){fail(10,x);return Bottom;}
 u.c=sig+1;return traitCall(sig,x,args,0,0,want,handled,explicitArgs?node(explicitArgs).a:0);}
 if(d[dest].tag==Service){
 // A plain function may be declared in the namespace of a service.
 int op=::operation(*this,dest,x);if(op<0){op=method(dest,x);b=0;}else service=dest;
 dest=op;}
 else{
 int f=method(dest,x);
 if(f<0)if(int of=node(b).op==TypeName?node(b).a:d[dest].generics?0:dest+Named,sig=of?typeOperation(*this,dest,of,x):-1;sig!=-1){
 if(sig<0||explicitArgs){fail(4,x);return Bottom;}
 u.c=sig+1;return traitCall(sig,x,args,0,0,want,handled,of);}
 if(f<0&&d[dest].tag==Enum)return variant(explicitArgs?applied(dest,explicitArgs,x):node(b).op==TypeName?node(b).a:dest+Named,x,a,1,want);
 // In T<A>.f(x), A are the type arguments of f, and all of them. They come as a list of types.
 if(int args=node(b).op==TypeName?applied(node(b).a):0){if(explicitArgs)fail(5,x);explicitArgs=-args;}
 dest=f;b=0;}}
 else if(b){
 // Dynamic receiver lookup follows lowering, so its effects are unknown here.
 prepare(b,-1);
 int start=h->no,base=pending,names=live;receiver=lower(b);
 // Ord for str delegates to the inherent cmp method. Resolving the trait
 // first would call Ord.cmp recursively instead of comparing the bytes.
 if(receiver==Str&&!explicitArgs&&eq(x,"cmp")){
 if(!a||node(a).next||node(a).op==Mut||node(a).op==Move){fail(4,x);return Bottom;}
 lower(a,Str);emit(RtOp,RtStrCmp);return Named+OrderingItem;}
 // The conversions of a number, to_u8 and so on, come before a trait method of the same name.
 if(!explicitArgs&&!a&&t[x].len>4&&t[x].len<7&&(number(under(receiver))||loose(under(receiver))))
 if(int to=conversionMethod(under(receiver),x))return to;
 if(!explicitArgs&&!a&&t[x].len==8&&eq(x,"to_owned")&&cloneView(*this,b,receiver,x))return receiver;
 // A visible method of the type wins even if several traits offer it.
 int decl=nominal(receiver);
 dest=decl<0?-1:dotMethod(decl,x);
 int sig=dest>=0?-1:traitMethod(receiver,x);
 if(sig==-2){fail(4,x);return Bottom;}
 if(sig>=0){
 if(explicitArgs){fail(4,x);return Bottom;}
 if(d[sig].muts&1){h->no=start;live=names;pending=base;}
 u.c=sig+1;return traitCall(sig,x,args,b,receiver,want,handled);}
 if(dest<0&&under(receiver)!=receiver){
 receiver=under(receiver);decl=nominal(receiver);
 if(decl>=0)dest=dotMethod(decl,x);}
 // What the compiler provides itself takes no type arguments.
 if(!explicitArgs&&!a&&t[x].len==5&&eq(x,"clone")&&cloned(*this,receiver,x))return receiver;
 if(!explicitArgs&&number(receiver)){
  if(int ty=numericMethod(*this,receiver,x,a))return ty;}
 if(decl<0)dest=builtin(receiver,x);
 if(dest<0&&!explicitArgs&&!a&&types.elem(receiver)&&eq(x,"len")){length(receiver);return U64;}
 // Eq and Ord of built-in and derived types have no impl that traitMethod could find. A linear type derives nothing.
 if(dest<0&&!explicitArgs&&types.kind(receiver)!=SimdOf&&!param(receiver)&&!linear(receiver)){
 int of=eq(x,"eq")?EqTrait:eq(x,"cmp")||eq(x,"unordered")?OrdTrait:-1;
 if(of>=0&&(of=::operation(*this,of,x))>=0)return traitCall(of,x,args,b,receiver,want,handled);}
 if(dest<0&&!explicitArgs&&receiver==Str)return strMethod(*this,x,a);
 if(dest<0&&!explicitArgs&&types.kind(receiver)==SimdOf){
  if(int ty=simdMethod(*this,receiver,x,a))return ty;
  dest=simdBuiltin(*this,receiver,x);}
 if(dest>=0&&d[dest].count&&d[dest].muts&1){
 // The callee writes through it, so pass its address instead.
 h->no=start;live=names;pending=base;
 // For a simple local, leaf already resolved the place and recorded its type.
 int id=node(b).op==Var?node(b).b-1:-1;
 if(unsigned(id)<unsigned(h->nl)){
 if(!writableLocal(id)|(h->locals[id].ref==LayerState))fail(4,x); // what a layer holds is lent
 address(id);coercePlace(d[dest].types[0],node(b).ty);}
 else{if(!writable(b))fail(4,x);coercePlace(d[dest].types[0],place(b));}}
 else if(dest>=0){
 if(d[dest].moves&1)owned(receiver,1);
 else if(mayAlias(b)&&d[dest].count&&!types.isSlice(d[dest].types[0]))isolateRead(b,dest,a);
 if(d[dest].count)coerce(d[dest].types[0],receiver);} // an array may be the receiver of a method of slices
 pending=base+1;b=0;}
 // A type decides which methods there are, so a build does not report this one in a test.
 if(dest<0||(!b&&d[dest].tag!=Fn)){fail(r->quiet&&receiver?4:10,x);return 0;}
 if(dest<base&&d[dest].space==StdTasksSpace&&!d[dest].member&&d[dest].tag==Fn&&eq(d[dest].name,"scope_token")){
 if(a||receiver||explicitArgs){fail(4,x);return Bottom;}
 return scopeToken(u,d[dest].ret);}
 if(d[dest].optional){supply(dest,args,receiver!=0);a=args;}
 targetCall={dest,x,a,service,receiver,explicitArgs,want,handled};
 return InvokeTarget;}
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
// The operation that Service.name(..) calls when nothing about the call has to be inferred, or -1.
// What invoke() checks about certain services or closures has to be excluded here.
D __noinline__ int Lower::serviceTarget(Node&v){
 int b=v.b;headNode=-1;
 if(guard||node(b).op!=Var||node(b).next||!upper(node(b).pos))return -1;
 int s=head(b);
 if(s>=0&&d[s].tag==Service&&d[s].space!=StdTasksSpace&&d[s].space!=StdSysSpace){
 int j=::operation(*this,s,v.pos);
 if(j>=0){
 Decl&f=d[j];
 // Without short-circuit: the loads go out together, and there is one branch.
 if(!(U(f.generics)|U(f.bounds)|U(f.intrinsic)|U(f.forwardRow)|f.moves|U(f.optional)|U(f.flags&(OtherTarget|CallsBack)))){
 int z=v.a;while(z&&node(z).op!=Closure)z=node(z).next;
 if(!z)return j;}}}
 headNode=b;headIs=s;return -1;}
// What call() and invoke() do for such an operation.
D __noinline__ int Lower::serviceCall(int dest,Node&v){
 int x=v.pos,n=0;bool handled=accept;accept=false;
 Decl&f=d[dest];
 if(f.io&~self->io||(f.fails&&!handled))fail(9,x);
 for(int z=v.a;z&&!r->error;z=node(z).next){
 if(n>=f.count){fail(4,x);return 0;}
 int op=node(z).op;bool mut=f.muts>>n&1;if(mut)h->owns=1;
 if(mut!=(op==Mut)||op==Move)fail(4,node(z).pos);
 direct=false;prepare(z,-1);owning=0;lower(z,f.types[n]);owning=0;
 if(!types.isSlice(f.types[n]))readArgument(z,-1);
 n++;}
 if(n!=f.count)fail(4,x);
 for(int q=0;q<f.needs;q++)authority(f.need[q],x);
 authority(f.owner,x);emit(CallSlot,n+f.needs+1,f.slot);
 if(f.fallible)emit(PushError);
 raised=f.fails;if(f.ret>=Named||f.views>>ViewHeld)h->owns=1;
 refer(dest);return f.ret;}
// Calls function dest. service is the one an operation belongs to, or -1. receiver is the type of
// the value already on the stack, or 0. explicitArgs is a list of nodes, minus a list of types, or 0.
D int receiverArgs(Lower&l,int trait,int ty,int*bound,int x);
// Finds type parameters that no argument names: in S: Sizer<T, V> the impl of Sizer for S gives V.
D __noinline__ void boundArguments(Lower&l,Decl&target,int*bound,int x){
 auto&t=l.types;
 for(int round=0;round<target.generics&&!l.r->error;round++){
 bool missing=false;
 for(int j=0;j<target.bounds;j++){
 int trait=t.a(target.bound[j])-Named,tail=t.b(target.bound[j]),who=t.a(tail);
 if(!l.d[trait].generics||!param(who))continue;
 int ty=bound[who-Param];if(!ty||loose(ty))continue;
 int unknown=t.b(tail);
 while(unknown&&!l.open(t.a(unknown),bound))unknown=t.b(unknown);
 if(!unknown)continue;
 int given[MaxFields]={},has=receiverArgs(l,trait,ty,given,x);
 for(int q=t.b(tail);q&&has&&!l.r->error;q=t.b(q),has=t.b(has))if(!t.unify(t.a(q),t.a(has),bound))l.fail(4,x);}
 for(int q=0;q<target.generics;q++)missing|=!bound[q];
 if(!missing)return;}
 l.fail(4,x);}
D __noinline__ void threadResult(Lower&l,Decl&target,int a,int*bound){
 // A named function needs a concrete callback type to lower as FnOf.
 // The worker packet supports only a u64 result. Preserve explicit types
 // and let threadTypes check the signature and the producer as usual.
 if(l.threadMember(target,"spawn")){
 int dst=a?l.node(a).next:0,entry=dst?l.node(dst).next:0;
 if(entry&&l.node(entry).op==Var)bound[1]=U64;}
}
// Keep the dictionary walk (including copy checks and substitution of
// compound bounds) off the recursive call path for unbounded functions.
D __noinline__ void callDictionaries(Lower&l,Decl&target,const int*bound,int x){
 l.dictionaries(target,bound,x);}
D __noinline__ int Lower::invoke(){
 auto [dest,x,a,service,receiver,explicitArgs,want,handled]=targetCall;
 Decl&target=d[dest];
 if(target.space==StdRuntimeSpace)checkForward(target,a,x);
 // compiler/check/call.blood seals raw Tasks operations. Generated scope
 // calls use CallSlot directly. Source programs get the two sizing queries.
 if(service>=0&&d[service].space==StdTasksSpace&&eq(d[service].name,"Tasks")&&
    (!keeps()||self->space!=StdTasksSpace)&&!eq(target.name,"width")&&!eq(target.name,"carrier_limit")){
   fail(5,x);return Bottom;}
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
 if(want&&target.generics&&target.ret!=Unit&&
    (param(target.ret)?!bound[target.ret-Param]:target.ret>=Composite&&open(target.ret,bound))&&
    !types.unify(target.ret,want,bound))
 for(int q=n;q<target.generics&&!receiver;q++)bound[q]=0;
 if(target.space==StdSysSpace&&target.generics==2&&!bound[1])threadResult(*this,target,a,bound);
 int row=target.forwardRow?types.b(target.fails):target.fails,spliced=0;
 n=receiver?1:0;
 for(int z=a;z&&!r->error;z=node(z).next){
 if(n>=target.count){fail(4,x);return 0;}
 bool mut=target.muts>>n&1;if(mut)h->owns=1;
 if(mut!=(node(z).op==Mut)||(node(z).op==Move&&!(target.moves>>n&1)))fail(4,node(z).pos);
 direct=true;
 if(target.moves>>n&1&&!target.generics&&target.tag==Fn&&types.isSlice(target.types[n]))handed(z,target.types[n]);
 else{if(!(target.moves>>n&1))prepare(z,service>=0?-1:dest,bound);
 if(node(z).op==Closure)splicing=lets(*this,target,n);
 // A bare T already fixed by the result, receiver or an earlier argument
 // needs no inference frame while its expression is lowered.
 int formal=target.types[n],known=target.generics&&param(formal)?bound[formal-Param]:0;
 argument(z,known?known:formal,bound,known?0:target.generics,target.moves>>n&1);}
 if(service>=0&&target.intrinsic&&types.isFn(target.types[n]))forC(z,target.types[n]);
 if(!(target.moves>>n&1)&&!types.isSlice(target.types[n]))readArgument(z,service>=0?-1:dest,bound);
 if(!n&&service>=0&&d[service].space==StdSysSpace)passJob(service,target,z,x);
 bool untold=node(z).op==Closure&&lets(*this,target,n);
 if(!r->error&&(untold||(target.forwardRow&&types.kind(target.types[n])==Failing))){
 // With an error of its own the callee returns either kind, and its row lists both.
 int own=target.forwardRow?types.b(target.fails):target.fails;
 int&out=(target.flags&InlineHint)&&!own&&node(z).op==Closure?spliced:row;
 out=callbackErrors(*this,z,out,untold);}
 n++;}
 if(row&&!handled)fail(9,x);
 if(spliced&&row)fail(5,x); // mixed rows need separate exits to distinguish a spliced failure
 if(spliced)pending-=n;
 // A literal may have found its type in a later argument.
 bool missing=false;
 for(int q=0;q<target.generics;q++)missing|=!(bound[q]=settle(bound[q]));
 if(missing&&!r->error)boundArguments(*this,target,bound,x);
 if(n!=target.count)fail(4,x);
 if(target.space==StdSysSpace&&target.member)threadTypes(target,a,bound,x);
 if(target.copied||target.bounds)callDictionaries(*this,target,bound,x);
 if(guard&&(service>=0||barred(target)))fail(5,x);
 for(int q=0;q<target.needs;q++)authority(target.need[q],x);
 n+=target.bounds+target.needs;
 if(target.layouts|target.typeIds)n+=layoutArguments(*this,dest,bound,x);
 if(service>=0){
 // Blood checks all arguments and authority, but only a build requires a Linux symbol.
 if((target.flags&OtherTarget)&&r->entry!=CheckPackage&&!targetDead(x))fail(5,x);
 authority(service,x);int direct=-1,end=-1;
 // An extern service that no layer provides has 0 for a provider.
 if(target.intrinsic){emit(Dup);direct=emit(Zero);}
 emit(CallSlot,n+1,target.slot);
 if(target.intrinsic){end=emit(Jump);patch(direct);emit(Invoke,dest,n+1);patch(end);}}
 else if(target.intrinsic&&!target.count&&targetIntrinsic(target.intrinsic,target.ret));
 else if(target.intrinsic){callSite=x;expandIntrinsic(*this,target,bound,target.intrinsic,BufOf);}
 else emit(Invoke,dest,n);
 if(spliced||(target.fallible&&(!target.forwardRow||row)))emit(PushError);
 if(spliced)passInline(*this,spliced,x);
 // The parent reads these. Arguments may have set them on the way here.
 raised=row;
 if(target.ret>=Named||target.views>>ViewHeld||(receiver&&(target.muts|target.moves)&1))h->owns=1;
 refer(dest);
 int ret=target.ret;
 if(!target.generics)return ret;
 if(param(ret)&&bound[ret-Param])return bound[ret-Param];
 return ret<Composite?ret:types.subst(ret,bound);}
// The arms of a match on local id. Words: see Marks. Matches nest, so only many variants pay for more than one.
template<int Words>D __forceinline__ int Lower::arms(Node&v,int want,int own,int id,int ty){
 int x=v.pos,decl=nominal(ty),result=Bottom,end=-1;
 bool kept=false,variants=decl>=0&&d[decl].tag==Enum,closed=false;
 Marks<Words>seen,all(variants?d[decl].count:2);
 for(int arm=v.b;arm&&!r->error;arm=node(arm).next){
 Node pat=node(arm);int miss=-1,armScope=live;
 if(closed){fail(4,pat.pos);break;}
 // Record what this arm covers for certain. An alternative may be covered already, but not all of them.
 Marks<Words>covers;int plain=-1;bool either=node(pat.b).op==PatOr,fresh=!either;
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
 if(seen.has(tag)){if(either)continue;fail(4,p.pos);break;}
 if(whole)covers.add(tag);
 if(!either&&!p.a&&!p.c&&p.b<0)plain=tag;}
 else if(p.op==PatTuple&&types.kind(ty)==TupleOf)covers.w[0]|=tupleCoverage(q,seen.w[0]);
 else if(p.op==PatLit&&ty==Bool&&node(p.a).op==Literal){
 U test=eq(node(p.a).pos,W("true"))?2:1;
 if(seen.w[0]&test){if(either)continue;fail(4,p.pos);}
 covers.w[0]|=test;}
 fresh=true;}
 if(!fresh)fail(4,pat.pos);
 if(!pat.c)seen.join(covers);
 bool sure=variants&&node(pat.b).op==PatVariant&&seen.covers(all);
 if(plain<0)pattern(pat.b,id,ty,miss,sure);
 else if(!sure){emit(Load,id);if(d[decl].arity)emit(Field,0);emit(Push,0,plain);emit(Eq,U64);miss=emit(Zero,miss);}
 if(pat.c){bool outer=guard;guard=true;lower(pat.c,Bool);guard=outer;pending--;miss=emit(Zero,miss);}
 closed=seen.covers(all);
 owning=own;
 int branch=lower(pat.a,result==Bottom||want==Bottom?want:result);pending--;kept|=lent==h->no;
 if(want==Bottom&&branch!=Bottom)branch=Unit;
 live=armScope;if(result==Bottom)result=branch;
 if(miss>=0){end=emit(Jump,end);patchChain(miss);}
 else if(node(arm).next&&!closed)fail(4,pat.pos);}
 if(!v.b||(!closed&&!r->error&&!enumCoverage(v.b,ty)&&!coverage(v.b,ty)))fail(4,x);
 patchChain(end);lend(kept);return result;}
D __noinline__ int Lower::manyArms(Node&v,int want,int own,int id,int ty){return arms<MemberWords>(v,want,own,id,ty);}
D __noinline__ int Lower::match(Node v,int want,int own){
 int ty=lower(v.a);pending--;
 int old=live,id=bind(-1,ty);emit(Store,id);
 if(types.kind(ty)==TupleOf)pairArms(v.b);
 int decl=nominal(ty);
 int result=decl>=0&&d[decl].tag==Enum&&d[decl].count>64?manyArms(v,want,own,id,ty):arms<1>(v,want,own,id,ty);
 live=old;return result;}
D __noinline__ void Lower::fieldDefault(int j,int decl,int ty,int*bound,bool generic){
 U space=home,names=spelled;int back=reads,below=floor,old=live;
 enter(decl);floor=live+1;spelled=0;
 argument(j,ty,bound,generic);
 home=space;reads=back;floor=below;spelled=names;live=old;}
// Named arguments have no record name until the callee supplies one. Expand
// omitted fields exactly as for a written record, in its declaration scope.
// Parse has read the defaults into the tree of the struct, see fieldNodes.
D __noinline__ int optionFields(Lower&l,int decl,int list){
 Decl&v=l.d[decl];int tail=0,end=0;
 for(int q=list;q;q=l.node(q).next)tail=q;
 for(int j=0;j<v.count&&!l.r->error;j++){
 if(!v.params[j])continue;
 int first=end+1,last=v.labels[j];if(last)end=last;
 bool given=false;for(int q=list;q;q=l.node(q).next)given|=l.same(l.node(q).pos,v.fields[j]);
 if(given)continue;
 if(!last){l.fail(5,v.params[j]);break;}
 int z=l.fetch(decl,first,last);if(!z)break;
 if(tail)l.node(tail).next=z;else list=z;
 tail=z;}
 return list;}
// A struct literal. They nest deeply, so the arrays only some of them need are in the functions below.
D __noinline__ int Lower::build(Node&v,int want){
 int c=v.c,x=v.pos,j=c>0?nominal(c):c<-1?-2-c:c<0?nominal(want):find(x);
 if(j<0||d[j].tag!=Struct){fail(4,x);return Bottom;}
 if(closed(j)){fail(10,x);return Bottom;}
 if(d[j].flags&Linear)h->owns=1;
 if(c<0&&!v.b&&d[j].fieldDefaults)v.a=optionFields(*this,j,v.a);
 return d[j].generics?~j:fields(v,j,nullptr);}
D __noinline__ int Lower::buildGeneric(Node&v,int want,int j){
 int bound[MaxFields]={},c=v.c;
 if(c>0)nominal(c,bound); // a dotted name comes without its arguments
 if(!bound[0]&&want&&nominal(want)==j)nominal(want,bound);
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
 if(node(z).b)fieldDefault(node(z).a,node(z).b-1,d[j].types[slot],bound,d[j].generics);
 else argument(node(z).a,d[j].types[slot],bound,d[j].generics);}
 if(v.b){slots=rest(v,j,bound,slots,n,seen);if(r->error)return Bottom;n=d[j].count;}
 if(n!=d[j].count){fail(4,v.pos);return Bottom;}
 if(shuffled(slots,n))reorder(slots,n);
 emit(Pack,n);return instance(j,bound,v.pos);}
// A record with more fields than slots has bits for. Every value waits in a local of its own. These
// are made first, in the order of the fields, so no table of them stays on the stack while literals nest.
// Until spread() packs them, ref of such a local is its field, counted from FirstField.
constexpr int FirstField=16;
D __noinline__ int Lower::fieldLocals(Node&v,int j){
 int first=h->nl,n=0;Marks<MemberWords>given;
 for(int z=v.a;z;z=node(z).next,n++){
 int slot=fieldOf(j,node(z).pos,Struct);
 if(slot<0||given.has(slot)){fail(4,node(z).pos);return 0;}
 given.add(slot);}
 if(!v.b&&n!=d[j].count){fail(4,v.pos);return 0;}
 for(int slot=0;slot<d[j].count&&!r->error;slot++)if(given.has(slot))bind(-1,U64,FirstField+slot);
 return first;}
// Finds the local of the field by halving. The locals made after them have a smaller ref.
D __noinline__ void Lower::storeField(int first,int slot){
 for(int step=MaxMembers/2;step;step/=2)if(int q=first+step;q<h->nl){
 int ref=h->locals[q].ref;if(ref>=FirstField&&ref<=FirstField+slot)first=q;}
 emit(Store,first);pending--;}
D __noinline__ int Lower::wide(Node&v,int j,int*bound){
 int old=live,first=fieldLocals(v,j);
 for(int z=v.a;z&&!r->error;z=node(z).next){
 int slot=fieldOf(j,node(z).pos,Struct);
 if(node(z).b)fieldDefault(node(z).a,node(z).b-1,d[j].types[slot],bound,d[j].generics);
 else argument(node(z).a,d[j].types[slot],bound,d[j].generics);
 if(!r->error)storeField(first,slot);}
 if(r->error)return Bottom;
 spread(v,j,bound,first);live=old;
 return r->error?Bottom:instance(j,bound,v.pos);}
// Packs the values wide() has stored, with the fields that are not given from the base.
D __noinline__ void Lower::spread(Node&v,int j,int*bound,int first){
 int base=-1,ty=0,from[MaxFields]={};
 if(v.b){
 h->owns=1;ty=lower(v.b,d[j].generics?0:j+Named);emit(Store,base=bind(-1,ty));pending--;
 if(nominal(ty,from)!=j){fail(4,v.pos);return;}}
 for(int slot=0;slot<d[j].count&&!r->error;slot++,pending++){
 if(first<h->nl&&h->locals[first].ref==FirstField+slot){h->locals[first].ref=0;emit(Load,first++);continue;}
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
 if(types.isClosure(consume(z,q?types.a(q):0)))fail(4,node(z).pos);if(q)q=types.b(q);}
 if(r->error)return Bottom;
 // Each element left its type in the tree. The list is made from its end.
 int list=0;
 for(int j=n-1;j>=0;j--){int z=v.a;for(int k=0;k<j;k++)z=node(z).next;list=types.make(Cons,node(z).ty,list);}
 emit(Pack,n);return types.make(TupleOf,list);}
// A for loop over the items of a list, or over a range that is a value.
// Parser::loopFor emits the body between the iterable and the ForIn
// node, including the filter and item of a comprehension. Check before
// lowering it so the item is saved before any write takes place.
D __noinline__ void Lower::isolateItem(Node&v,int elem){
 if(r->error||!whole(elem))return;
 int source=v.b,body=v.c;
 auto root=[&](int j,int&field){
 while(j>0&&(node(j).op==Member||node(j).op==Index||node(j).op==Range)){
 field=node(j).op==Member?node(j).pos:-1;
 j=node(j).a;}
 return j>0&&node(j).op==Var?node(j).pos:-1;};
 int field=-1,base=root(source,field);
 for(int j=source+1;j<=body;j++){
 Node&u=node(j);
 // Function values can hide writes. A named place on a different
 // root or a disjoint first field cannot change this collection.
 if(u.op==Assign){if(base>=0&&!same(u.pos,base))continue;}
 else if(u.op==CallOf||(u.op==Call&&local(u.pos))){}
 else if(u.op==Move||u.op==Mut||u.op==Set||(u.op==Call&&u.b>0)){
 int other=-1,name=root(u.op==Call?u.b:u.a,other);
 if(name>=0&&base>=0&&!same(name,base))continue;
 if(name>=0&&base>=0&&other>=0&&field>=0&&!same(field,other))continue;}
 else continue;
 // A completed let owns its value. Skip only simple initial bindings:
 // a defer, closure or nested loop may read an earlier expression later.
 // Keep the entire statement containing the first possible write.
 if(node(v.a).op==PatBind&&node(body).op==Block){
 int name=node(v.a).pos,start=source+1;
 for(int q=node(body).a;q&&q<j&&node(q).op==Let&&!node(q).b;q=node(q).next){
 int i=start;
 for(;i<q;i++){
 int op=node(i).op;
 if(op!=Var&&op!=Member&&op!=Literal&&op!=Tuple)break;}
 if(i!=q)break;
 start=q+1;}
 int i=start;
 for(;i<=body;i++){
 Node&use=node(i);
 if((use.op==Var||use.op==Assign||use.op==Call)&&same(name,use.pos))break;}
 if(i>body)return;}
 if(safeArgumentType(elem,true))duplicate(elem);
 return;}}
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
 int range=bind(-1,list),end=bind(-1,U64),at=bind(node(a).pos,U64,ReadName);emit(Store,range);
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
 if((elem>=Named||param(elem))&&!mut&&node(b).op!=Move)isolateItem(v,elem);
 if(node(a).op==PatBind){int item=bind(node(a).pos,elem,mut?ByAddress:named);node(a).b=item+1;emit(Store,item);}
 else{
 if(!irrefutable(a))fail(4,x);
 int item=bind(-1,elem,mut?ByAddress:0);emit(Store,item);pattern(a,item,elem,miss);
 for(int q=item+1;q<h->nl;q++)if(h->locals[q].ref==Alias)h->locals[q].ref=named;}
 lower(c,Bottom);emit(Drop);loop=outer;live=names;
 patchChain(here.continues);
 emit(Load,id);emit(Push,0,1);emit('+',U64);emit(Store,id);
 repeat(start,mark);patch(z);return ended(here,before,other);}
D __noinline__ int checkedDivision(Lower&l,Node v,int want){
 v.op=sourceOp(v.op);
 int ty=l.operation(v,want);
 if(l.r->error||!l.h->no)return ty;
 int pc=l.h->no-1;
 Op&ins=l.h->ir[pc];
 if(ins.op!=v.op)return ty;
 if(loose(ty)){ins.val=U(v.pos)<<32|unsigned(v.b);l.divisors=true;}
 else{l.h->no=pc;l.checkDivisor(v.b,ty,v.pos);l.h->no=pc+1;}
 return ty;}
D __noinline__ int Lower::extended(Node v,int want,int own){
 int x=v.pos,a=v.a,b=v.b,c=v.c;
 switch(v.op){
 case DivCandidate:case RemCandidate:return checkedDivision(*this,v,want);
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
 int result=types.array(ty,n);if(!n||!result||types.isClosure(ty)){fail(4,b);return Bottom;}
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
 if(node(a).op==PatVariant&&node(a).b==-1&&eq(node(a).pos,"Some"))ofOption(b);
 int old=live,ty=consume(b,0);live=old;if(lent==h->no)part(true,ty,x,1); // its names may change their lists
 pending--;
 int id=bind(-1,ty),miss=-1;emit(Store,id);
 pattern(a,id,ty,miss);
 if(miss>=0){
 if(!c){fail(4,x);return Bottom;}
 int names=live,count=names-old,cap=h->names,end=emit(Jump);
 if(h->nl+count>cap||names+count>cap){fail(ShortBody,x);return Bottom;}
 for(int k=0;k<count;k++)scope[cap-1-k]=scope[old+k];
 h->names=cap-count;patchChain(miss);live=old;
 if(lower(c)!=Bottom)fail(4,x);
 emit(Drop);patch(end);h->names=cap;
 for(int k=0;k<count;k++)scope[old+k]=scope[cap-1-k];
 live=names;}
 emit(Push);return Unit;}
 case Set:{
 if(!writable(a,false))fail(4,x);if(thunk||passing)h->owns=1;
 int base=pending,ty=place(a);pending=base+1;
 if(c){
 int op=c==PlusEq?'+':c==MinusEq?'-':sourceOp(c);
 bool bits=op=='&'||op=='|'||op=='^'||op==Num::Shl||op==Num::Shr;
 ty=settle(ty);if(!loose(ty)&&(bits?!integer(ty):!number(ty)))fail(4,x);
 emit(Dup);emit(LoadInd);pending++;
 if(op!=Num::Shl&&op!=Num::Shr)lower(b,ty);else if(types.kind(shiftCount(b,ty,x))==SimdOf)fail(4,x);
 if(op=='/'||op=='%')checkDivisor(b,settle(ty),x);
 arithmetic(op,settle(ty));}
 else consume(b,ty);
 emit(StoreInd,settle(ty));emit(Push);return Unit;}
 case Loop:{
 LoopScope here{-1,-1,pending,live};LoopScope*outer=loop;
 int old=live,n=0;
 here.result=bind(-1,U64);here.ty=want;here.state=h->nl;
 for(int z=a;z&&!r->error;z=node(z).next){lower(z);emit(Drop);pending--;n++;h->locals[h->nl-1].name=-1;} // no initial value sees these names
 if(!r->error&&h->nl!=here.state+n)here.state=adjoin(a,old+1,n);
 for(int z=a,k=0;k<n&&!r->error;z=node(z).next,k++)h->locals[here.state+k].name=node(z).pos;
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
 if(!types.isFn(fn)){fail(4,x);return Bottom;}
 closure(v,types.a(fn),types.b(fn),kind==Failing,kind==Failing?types.b(want):(types.kind(fn)==BareFnOf?-1:0));return want;}
 }
 fail(5,x);return Bottom;}
// Binds the parameters of the closure v, whose types are the list q, and returns their number. Apart, so that this loop
// takes no room in the frames of nested closures.
D __noinline__ int Lower::closureParameters(const Node&v,int q){
 int n=0;
 for(int z=v.a;z&&!r->error;z=node(z).next){
 Node p=node(z);
 if(!q||(p.a&&p.a!=types.a(q))){fail(4,p.pos);break;}
 bind(p.pos,types.a(q),types.kind(q)==ConsMut?ByAddress:Alias);q=types.b(q);n++;}
 if(q&&!n&&!types.b(q)&&types.a(q)==Unit){bind(-1,Unit);n++;q=0;}
 if(q)fail(4,v.pos);
 return n;}
// Emits a body in line, skipped by a jump, and leaves its record on the stack.
// ret=0 infers the result. Returns the result type.
D __noinline__ int Lower::closure(Node v,int params,int ret,bool fallible,int errors){
 bool bare=errors<0;if(bare)errors=0;
 // A result type written on the closure must be the one its context asks for.
 if(v.c<0)v.c=~v.c; // lowered before, see callbackErrors()
 if(v.c){if(ret&&ret!=v.c)fail(4,v.pos);ret=v.c;}
 int skip=emit(Jump),entry=h->no,old=live,base=pending;
 // Every closure leaves 0 behind a value: an @inline function may call it, see calledBack().
 bool lets=splicing;splicing=false;
 Thunk here{0,live,ret,false,true,thunk};LoopScope*outer=loop;Handler*outside=handler;bool nested=acting;
 loop=nullptr;handler=nullptr;acting=false;thunk=&here;
 here.inferErrors=lets||(errors&&types.a(errors)==RowE);
 here.errors=here.inferErrors?0:errors;
 here.save=bind(-1,U64);
 int first=h->nl,n=closureParameters(v,params);
 int enter=emit(EnterClosure,here.save,U(unsigned(first))|U(n)<<32);
 pending=0;owning=2;
 int got=lower(v.b,ret);
 if(got!=Bottom)finish();
 captures=here.captured;
 if(bare&&here.captured)fail(4,v.pos);
 if(!here.captured)h->ir[enter].val|=OwnFrame;
 thunk=here.outer;loop=outer;handler=outside;acting=nested;live=old;pending=base;
 patch(skip);emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);
 if(fallible||lets)raised=here.errors;
 if(got==Bottom&&ret)got=ret;
 gives|=got==Str||holds(*this,got,true);
 return got;}
// The function that the expression j names, with its namespaces or without, or -1.
D __noinline__ int Lower::functionNamed(int j){
 int from=j,f=-1;while(node(from).op==Member)from=node(from).a;
 if(node(from).op!=Var||node(from).b)return -1;
 if(from==j)f=find(node(j).pos);
 else{Path q;if(dotted(node(j).a,q))f=q.find(*this,node(j).pos);}
 return f>=0&&d[f].tag==Fn?f:-1;}
D __noinline__ int Lower::functionType(const Decl&f,int kind){
 int list=0;
 for(int j=f.count-1;j>=0;j--)list=types.make(f.muts>>j&1?ConsMut:f.moves>>j&1?ConsMove:Cons,f.types[j],list);
 return types.make(kind,list,f.ret);}
// A named function used as a value: a closure that only forwards its arguments.
D __noinline__ int Lower::functionValue(int dest,int x,int want){
 Decl&f=d[dest];
 int kind=types.kind(want),fn=kind==Failing?types.a(want):want;
 if(rawThread(f)||f.intrinsic||f.generics||f.io||f.forwardRow||(f.fails&&kind!=Failing)||
 (f.needs&&(!want||types.kind(fn)!=FnOf))){fail(4,x);return Bottom;} // with a provider it captures, as a closure does
 int ty=functionType(f,want&&types.kind(fn)==FnOf?FnOf:BareFnOf);
 if(want&&fn!=ty){fail(4,x);return Bottom;}
 int skip=emit(Jump),entry=h->no,old=live;
 Thunk here{0,live,f.ret,false,!f.fallible,thunk};thunk=&here;
 here.save=bind(-1,U64);int first=h->nl;
 for(int j=0;j<f.count;j++)bind(-1,f.types[j]);
 emit(EnterClosure,here.save,U(unsigned(first))|U(f.count)<<32|(f.needs?0:OwnFrame));
 for(int j=0;j<f.count;j++)emit(Load,first+j);
 for(int q=0;q<f.needs;q++)authority(f.need[q],x); // those in scope here, not where it is called
 emit(Invoke,dest,f.count+f.needs);leave();
 thunk=here.outer;live=old;patch(skip);
 emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);
 if(kind==Failing)raised=f.fails;
 gives|=holds(*this,f.ret,true);
 return want?want:ty;}
KERNEL void __maxnreg__(64) resolve(Job g,int part){
 INDEX+g.base;if(!g.mine(i,part))return;
 Decl&d=g.d[i];
 // A deriver may call any function of the library, and must not run the half of one. An error of own.cuh comes later and
 // leaves the code whole.
 if(g.keeps())g.f[i].no=0;
 if((!d.code()&&d.tag!=Test)||(g.keeps()&&d.failure))return;
 if((part==DeriveOnly)!=bool(d.flags&DeriveHelper))return;
 // Only l gets the private report. With it in g too, the stack would hold the Job twice.
 Report localReport;Lower l{g,nullptr,&d,0,nullptr,0,0};if(!l.worker(localReport,true,Resolving))return;
 localReport.special=~(i-g.base);
 if(g.keeps())localReport.own=&d.failure;
 // The header stays in this worker: every operation counts in it.
 Function own=g.f[i],*h=&own;h->nl=h->no=h->owns=h->mark=0;l.h=h;l.scope=h->scope;l.enter(i);
 for(int j=0;j<d.count;j++)l.bind(d.fields[j],d.types[j],d.muts>>j&1?ByAddress:d.moves>>j&1?0:Alias);
 for(int j=0;j<d.count;j++){int ty=d.types[j];if(l.types.kind(ty)==Failing)ty=l.types.a(ty);if(l.types.isFn(ty)&&holds(g,l.types.b(ty),true))l.gives=true;}
 for(int j=0;j<d.bounds;j++)l.bind(-1,d.bound[j]);
 for(int j=0;j<d.needs;j++)l.bind(-1,Named+d.need[j]);
 if(d.owner<0){
 for(unsigned mask=d.layouts;mask;mask&=mask-1)l.bind(-1,U64);
 for(unsigned mask=d.typeIds;mask;mask&=mask-1){l.bind(-1,U64);l.bind(-1,U64);}}
 if(d.owner>=0)l.bind(-1,U64);
 if(d.cleans){l.bind(-1,U64);l.bind(-1,U64);}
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
 if(l.gives)h->owns|=3;
 if(l.callsBack)h->owns|=FailingCallback; // only now: the lines above set owns to 1
 if(g.keeps()&&l.r->error)own.no=0;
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
