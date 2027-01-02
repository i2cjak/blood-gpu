#pragma once
#include "symbols.cuh"
#include "literals.cuh"
// The check-mode signatures pass can turn a Test into a Fn. Its name still
// reserves a symbol but never becomes a callable declaration.
constexpr int TestName=1<<28;
#include "types.cuh"
#include "numeric.cuh"
constexpr int MaxNeeds=8,MaxServices=24,MaxOps=64;
// Sig is a service operation. A Layer compiles to its constructor. Group is a named set of layers.
// A Refined type, `type N = T where rule`, compiles to the function self -> bool of its rule.
// ret is Bool and types[0] is T.
// A Const compiles to a function without parameters whose root is an expression.
// A Test is resolved like a function without parameters, but it leaves no code in a build.
enum {Fn,Struct,Enum,Service,Layer,Sig,Group,Trait,Impl,Test,Const,Refined}; // Trait and Impl: traits.cuh
// Everywhere: marked @prelude, so found without its namespace. LikeC: @repr(C), and not a union.
// Bare: @repr(transparent).
enum {Pub=1,Priv=2,Linear=4,Copied=8,DeriveEq=16,DeriveOrd=32,DeriveShow=64,Everywhere=128,InlineHint=256,LikeC=512,Bare=1024,Wraps=2048,NeedClone=4096,HasCloneFn=8192,DeriveHelper=1<<15,DeriveBits=1<<16,DeriveHash=1<<17,DeriveOther=1<<18,OtherTarget=1<<22,WorkerBinding=1<<23,CustomLayout=1<<24,
 CallsBack=1<<25, // An @inline function with a callback that has no `fails E`: see calledBack()
 Wipes=1<<27,ReadsHeap=1<<29, // bit 28 is TestName
 Attributed=1<<26}; // Decl.flags. More than one plain @inline, @cold or @overflow of a function: see markedBefore()
// Match the same dotted namespace state as Names::extend. Keep this constant
// so recognition never needs to rescan a namespace.
constexpr U spaceOf(const char*name){
 U h=14695981039346656037ull;
 while(*name)h=(h^(unsigned char)*name++)*1099511628211ull;
 return h;
}
constexpr U StdSpace=spaceOf("std"),StdSliceSpace=spaceOf("std.slice"),StdSyncSpace=spaceOf("std.sync"),StdTasksSpace=spaceOf("std.tasks"),StdHotSpace=spaceOf("std.hot"),StdMemSpace=spaceOf("std.mem"),StdSysSpace=spaceOf("std.sys"),StdRuntimeSpace=spaceOf("std.rt"),StdCellSpace=spaceOf("std.cell"),StdBufSpace=spaceOf("std.buf");
// The scalars come first: a worker that only looks an item up touches no more than them, and
// only they start at zero. Aligned, so that a whole header moves in 16-byte loads and stores.
struct alignas(16) Head{
 int tag,name,begin,body,end,ret,count;
 int member;        // f in fn T.f, or 0
 U space;           // where the name is found, see Names. fn std.buf.new is new in std.buf
 U inside;          // the namespace its own text is read in
 int file;
 int spaces;        // token of the last namespace declared behind this item, or 0
 // Operations directly follow their service or layer, which is their owner. An operation's
 // slot is its position in the service, and home is that service. The slot of a layer is its number
 // of lets, which stand behind its parameters in fields and types. The slot of main is the number of
 // services it needs: nobody passes them, so they do not count in needs.
 int owner,ops,slot,home;
 int flags,generic; // generic: token of the first type parameter name, or 0
 int generics;      // number of type parameters of a function, struct or enum
 int arity;         // see Decl::params
 int io;            // std.sys services in needs: 1 Stdio, 2 Env, 4 Fs, 8 Clock, see lower_sys.cuh
 int needs,bounds;
 int where;         // last token of the namespace that `space` comes from, or 0
  int region;        // what a call can release, see region.cuh
 int rules;         // token of the first requires or ensures clause, or 0
 int intrinsic;     // text token of `fn f() = @intrinsic("text")`, or 0. Expanded where it is called.
                    // For an operation of an extern service, the C symbol it binds
 unsigned short directTypeIds; // immutable once signatures have been read
 unsigned short typeIds;       // bit i: two hidden nominal type-id words (lo, hi) for generic parameter i
 U privs;           // bit i: field or variant i is priv. Bit 63: one from 63 on is, see privMember()
 // Bit i: the type of field, parameter or payload i names a view, at any depth. See ViewResult.
 // Of a struct or enum, bit 60 stands for all from there on.
 U views;
 int fails,services; // type lists (Cons): error types of the fails row, services of the needs row
 U muts,moves; // bit i: parameter i is declared mut or move
 U optional;        // bit i: parameter i has a default, whose first token is in params. For an enum
                      // 1 if any payload word has one, see checkDefaults
 unsigned short directLayouts; // immutable once signatures have been read
 unsigned short wrappedLayouts; // parameters forwarded into records with extra fields
 bool fieldAttributes; // field or variant annotations can change source layout
 unsigned char cleans; // of a layer: 1 it has a defer, 2 an errdefer, see Lower::construct
 bool rest;            // of a layer: `..` hands the operations it leaves out to the layer outside
 bool fieldDefaults;   // a field of this struct has a default, see Parser::defaults
 U failure;         // of an item of the kept part: byte<<32|code of its error, or 0. Set for no other
 static_assert(MaxFields<=16);
 unsigned copied;     // bit i: type parameter i is bound by Copy, see bounds
 bool forwardRow; // a callback parameter binds the open failure row E
 bool fallible; // returns an error word. An operation follows its service, whatever its own row
 unsigned short layouts; // bit i: one hidden layout word for generic parameter i
 // An operation of an extern service is a function too, see lower_extern.cuh. So is one with a
 // default body, which layers without their own version use.
 D bool standard()const{return tag==Sig&&body&&!intrinsic;}
 D bool code()const{return (tag==Fn&&!intrinsic)||tag==Layer||tag==Const||tag==Refined||(tag==Sig&&(intrinsic||body));}
 D bool hasBody()const{return code()||(flags&HasCloneFn);}
};
// Entries past count, arity, needs or bounds are undefined.
// One word for each member of a declaration. Most have few. Only a struct, an enum or a
// function has more than MaxFields, and those behind lie in the member pool, see place().
struct Members{
 int near[MaxFields];int*far;
 D int&operator[](int j){return j<MaxFields?near[j]:far[j];}
 D int operator[](int j)const{return j<MaxFields?near[j]:far[j];}
};
// Bits of Decl::views for the result of a function: it is a view, its type names one at any depth,
// or it can hold a view or slice at all (see region.cuh). In a struct or enum they are members.
constexpr int ViewResult=63,ViewNamed=62,ViewHeld=61;
D U members(int count){return count>0?~0ull>>(64-min(count,64)):0;} // a bit for each, of 64 at most
// A bit for each member of a declaration, for W*64 of them.
template<int W>struct Marks{
 U w[W];
 D explicit Marks(int count=0){for(int q=0;q<W;q++)w[q]=members(count-64*q);}
 D bool has(int j)const{return w[W>1?j>>6:0]>>(j&63)&1;}
 D void add(int j){w[W>1?j>>6:0]|=1ull<<(j&63);}
 D void join(const Marks&o){for(int q=0;q<W;q++)w[q]|=o.w[q];}
 D bool covers(const Marks&all)const{for(int q=0;q<W;q++)if(all.w[q]&~w[q])return false;return true;}
};
constexpr int MemberWords=MaxMembers/64;
constexpr U HasLinear=1ull<<37; // in Decl::facts: a value of this type is linear or holds one that is
struct Decl:Head{
 Members fields,types;
 // For structs, params[i] is the token of field i's default value, or 0.
 // For enums, types[i] begins variant i's payload in params; arity is
 // the total number of payload words across variants. If optional, types[count+w] is where the
 // default of word w ends, or 0.
 // A layer lists the services it provides here, a group its member layers, and a service its
 // default layer.
 Members params;
 // Enum payload labels, or for a generic function the forward layout
 // links used to check concrete sizes through calls (see layoutLink).
 Members labels;
 int need[MaxServices];
 int bound[MaxNeeds]; // trait bounds, see boundType. An impl passes its own to its operations
 U facts; // what the ownership pass found out about a struct or enum, see own.cuh
 D int width(int i)const{return (i+1<count?types[i+1]:arity)-types[i];}
 // Arguments, one dictionary per bound, one provider per needed service, layout words, then an operation's
 // own provider record or dictionary. A layer with cleanups takes two words more, see Lower::construct.
 D int inputs()const{return count+bounds+needs+(cleans?2:0)+(owner<0?__popc(layouts)+2*__popc(typeIds):0)+(owner>=0);}
};
// Found through the table that indexMembers made. The bound is for an item of the library that failed before it.
D __noinline__ int indexedMember(Source&g,const Decl&d,int name){
 int n=d.count,q=Names::hash(g,name)%unsigned(n);
 for(int probe=0;probe<n;probe++,q=q+1<n?q+1:0){
 int j=d.fields[n+q];if(unsigned(j)>=unsigned(n))break;
 if(g.same(d.fields[j],name))return j;}
 return -1;}
// The member of struct or enum d with this name, or -1.
// Preserve the caller's spelling comparison in the inline search.
template<class G> D int memberOf(G&g,const Decl&d,int name){
 if(d.count>MaxFields)return indexedMember(g,d,name);
 for(int j=0;j<d.count;j++)if(g.same(d.fields[j],name))return j;
 return -1;}
// Whether field or variant j is priv. From 63 on its declaration says so: priv stands before its name, or before
// a field of the variant.
D __noinline__ bool markedPriv(Source&g,const Decl&d,int j){
 if(g.word(d.fields[j]-1)==W("priv"))return true;
 if(d.tag==Enum)for(int q=d.types[j],end=q+d.width(j);q<end;q++)if(d.labels[q]&&g.word(d.labels[q]-1)==W("priv"))return true;
 return false;}
D bool privMember(Source&g,const Decl&d,int j){return j<63?d.privs>>j&1:d.privs>>63&&markedPriv(g,d,j);}
// Whether the type of field j of a struct names a view. From 60 on a field of a type that can hold none is told apart.
D bool viewField(const Decl&d,int j){return j<60?d.views>>j&1:(d.views>>60&1)&&(d.types[j]==Str||d.types[j]>=Named);}
enum NodeKind{Block=300,Let,Assign,While,If,Return,Call,Var,Member,Literal,Part,Cat,Show,Build,Vector,Index,Neg,Not,Empty,Provide,For,Is,Match,Arm,Break,Continue,Variant,
 // Reserved for the full language. Fields not named are 0. Lists chain through next.
 Contract,  // the root of a function with rules: a=Rule list, b=body
 Rule,      // requires: a=condition. ensures: b=condition, pos=the name of the result
 Fail,      // a=error value
 Propagate, // a=value, postfix ?
 Default,   // a ?? b
 Try,       // a=body, b=Arm list, c=1 with a catch clause
 Defer,     // a=action, b=1 for errdefer
 Tuple,     // a=list. A Member whose pos is a number token selects from it
 Set,       // a=place, b=value, c=operator token kind for compound assignment
 Loop,      // a=Let list of state, b=body. Break and Continue then carry a=values
 Closure,   // a=ParamDecl list, b=body
 ParamDecl, // pos=name, a=type or 0, b=1 mut, 2 move
 Mut,Move,  // a=place, at a call site. Same value as a
 PatBind,PatWild,PatLit, // pos=token, PatLit a=Literal. PatBind c: 1 + the const a dotted name stands for
 PatVariant,// pos=name, a=pattern list, b=qualifier token or -1,
            // c: bit 0 with .., bit 1 written with braces, so a=PatField list
 PatTuple,PatOr, // a=pattern list
 PatStruct, // pos=type name, a=PatField list, c=1 with ..
 PatField,  // pos=field, a=pattern or 0
 LetPat,    // a=pattern, b=value, c=else block
 ForIn,     // a=pattern, b=iterable (maybe Mut or Move), c=body. next of the pattern is its written type
 ForElse,   // a=For or ForIn, b=else block, run when nothing broke out. Break carries a value
 Upto,      // a=inclusive end of a range or slice. In a slice its value is a+1; a for loop reads a itself
 Span,      // a..b as a value, c=1 when b is included
 Typed,     // a=value, b=its declared type
 Assert,    // a=condition, or 0 to fail always
 Repeat,    // [a; b], b=number token
 TypeName,  // pos=name, a=type. Stands before .Variant or .function
 CallOf,    // a=callee value, b=argument list. Call has a plain name or a method
 Elsewhere, // a=default of a parameter of function b, whose names are those of its declaration
 Using,     // an entry of Provide. pos=layer, a=arguments, b=1+service of S = L
 Gather,    // [e for p in xs if c]: a=For or ForIn, whose body is Grow or an If around it, b=Grow
 Grow,      // a=e. Resolve puts the local with the buffer in b, +1, and the type wanted for the items, or 0, in c
 Quote,     // a=body block of `quote { ... }`, or 0. c=1 when not plain(): then b=its Splice list, whose c is the token behind each
 Splice,    // a=expression of `$ident` or `$(expr)` inside quote
 SpliceList,// a=expression of `..$ident` or `..$(expr)` inside quote
 SpliceField,// a=base, b=name expression of `$base.$name` inside quote
 QuoteRecord,// a=head, b=field list (Member / SpliceList) inside quote
 QuoteLet, // pos=name (or 0 if spliced), a=value, b=spliced type expr, c=spliced name expr (if pos==0)
 TaskTimeout, // a=duration expression, b=isolated body
 TaskScope, // a=optional max_concurrency literal token, b=body
 TaskGroup, // all/race/race_ok. a=linked worker arms, b=escaping errors, c=all arm errors
 TaskFork,  // a=first worker local + 1, b=body, c=scope token local + 1, negated for a generated race arm
 DivCandidate,RemCandidate}; // / or % with a potentially zero literal expression
D int sourceOp(int op){return op==DivCandidate?'/':op==RemCandidate?'%':op;}
// Shapes the comments above leave open:
// Call f<T>(..) has b=-1-l for its list l of types, as Empty nodes with a=type. In x.f<T>(..) it is next of x.
// Propagate with a=0 is the body of the catch arm _ => ?
// Provide  a=Using list, b=body
// Call     a=arguments, b=0 plain name, receiver node, -1 Stdio, or -1-h with type arguments h (Empty, a=type)
// Build    a=Member list, b=..base or 0, c=0, a full type, or -1 when the context gives it
// Variant  a=list, b=0 none, 1 arguments, 2 Member list, c=0 or the expression naming the enum
// Every node follows all nodes evaluated before it; own.cuh scans them in order.
// Resolve records what names refer to, all +1: the local in Var.b, Let.c, Assign.c,
// PatBind.b and PatField.b, the field in Member.c, the declaration in Call.c.
struct Node{int op,pos,a,b,c,next,ty;};
constexpr int Viewed=1<<20; // in c of a place: an array here became a slice
constexpr int LentList=1<<21; // in c of an Index while resolve is at its index: the list is part of a constant
struct Op{int op,a;U val;};
struct Local{int name,ty,weight,reg,ref;};
// Arrays live in the shared arena. nodes, ops and names are their capacities.
constexpr int FailingCallback=4; // in Function.owns: a closure fails whose type does not say so, see calledBack()
struct Function{
 int nn,root,no,nl,len,start,nodes,ops,names;
 int owns; // set by resolve when own has something to check. 2: some callback may return a view
 int mark;           // see region.cuh
 Node*tree;Local*locals;Op*ir;int*pc,*scope;
};
constexpr U LowerGrowthLimit=128ull<<20;
// The scan input survives through resolve. Its last word records the
// growth requested by this item, independently of worker order.
struct Slice{U bytes;int space,shift;};
static_assert(sizeof(Slice)==16);
struct RequestReport:Report{Slice*sizes=nullptr;U growth=0;int firstShort=0,uneven=0;}; // uneven: see measure()
constexpr int GrowBody=4;
constexpr int LastParse=((Parsing+1)<<StageShift)-1;
constexpr int LastResolve=((Resolving+1)<<StageShift)-1;
constexpr int LastOwn=0x7ffffffe; // one less than the position of a report without an error
// Parse, resolve and own put the complemented item index in their private
// report. Stop at the end of that stage so its other workers can report
// their shortages too, but no later stage sees an incomplete body.
D __noinline__ void shortBody(Report*r,int pos){
 if(r->error)return;
 if(!r->shared||r->special>=0){r->reduce(8,pos);return;}
 r->error=8;
 auto*rep=static_cast<RequestReport*>(r->shared);
 Slice&size=rep->sizes[~r->special];
 atomicMin(&rep->firstShort,pos);
 if(size.shift<6){
 size.shift+=3;
 // All three arrays grow together. Charge the full increase before replay.
 atomicAdd(&rep->growth,7*size.bytes);
 }else atomicMax(&rep->growth,LowerGrowthLimit+1);
 atomicOr(&rep->special,GrowBody);
 // Kept errors are per declaration. Later passes skip failed items,
 // and linkLibrary runs only after the retry decision.
 if(r->own)*r->own=(U(pos)<<32)|8;
 else rep->reduce(8,min(r->pos|((1<<StageShift)-1),LastOwn));}
struct Job:Source{Decl*d;Function*f;unsigned char*out;int room;Names names;Types types;
 // Out of line: inlined at every call site it makes resolve and parse slower. It takes values,
 // because a call with the address of a Job keeps the whole Job on the stack.
 D __noinline__ static void failAt(Report*r,Token*t,int n,int code,int i){r->reduce(code,i>=0&&t[i].k?t[i].pos:n);} // hidden locals have names below 0
 D void fail(int code,int i){failAt(r,t,n,code,i);}
 D bool keeps()const{return !base;} // this is the kept part, not a request
 // True when a newline separates token j from the one before it.
 D bool line(int j){
 if(!k(j))return true;
 for(int z=t[j-1].pos+t[j-1].len;z<t[j].pos;z++)if(s[z]=='\n')return true;
 return false;}
 U home=0; // namespace of the declaration this worker is reading
 // Its index, as ~index when its own path is not home: fn std.buf.new sees std.buf from any
 // namespace, and a method T.f sees the other functions of T.
 int reads=0;
 D void enter(int i){
 const Decl&e=d[i],&o=e.owner<0?e:d[e.owner];
 home=e.inside;reads=o.member||o.space!=home?~i:i;}
 // Out of line: inlined into Lower::visit, a lookup loop slows resolve tenfold.
 D __noinline__ int entry(int name,int member,U space){
 for(int level=0;level<names.levels();level++)for(unsigned p=Names::hash(*this,name,member,space);;p++){
 int j=names.at(level,p);if(j<0)break;
 if(named(j,name,member,space))return visible(j)?j:-1;}
 return -1;}
 D bool upper(int x){char c=s[t[x].pos];return c>='A'&&c<='Z';}
 // Whether token x is written like u64 or f32. std declares the constants and functions of those types in
 // std.u64 and so on, and Blood also takes their names without std.
 D bool numberName(int x){
 const char*c=s+t[x].pos;int n=t[x].len;
 if(n<2||n>4||(*c!='u'&&*c!='i'&&*c!='f'))return false;
 while(--n)if(c[n]<'0'||c[n]>'9')return false;
 return true;}
 // Below the path of the item itself. x is the last token of a dotted name, or its only one.
 D __noinline__ int beside(int x,int member){
 const Decl&e=d[~reads],&o=e.owner<0?e:d[e.owner];
 if(o.member)return member||k(x-1)=='.'?-1:entry(o.name,x,o.space);
 int q=x;U space=o.space;while(k(q-1)=='.'&&k(q-2)=='a')q-=2;
 for(;q<x;q+=2)space=Names::extend(*this,space,q);
 return entry(x,member,space);}
 // A bare name belongs to the current namespace, or else to the path of the item, or else to the
 // root, or else to the prelude of std.
 D int find(int name,int member=0){
 const Token v=t[name];if(!v.k)return -1;
 int j=meant(v);
 if(j>=0)return member?entry(d[j].name,member,d[j].space):j;
 j=entry(name,member,home);
 if(j<0&&reads<0)j=beside(name,member);
 if(j<0&&home)j=entry(name,member,0);
 return j<0?shared(name,member):j;}
 // What std marks @prelude. It is in std itself, or in the std.sync or std.mem of a library.
 D __noinline__ int shared(int name,int member){
 for(U space:{StdSpace,StdSyncSpace,StdMemSpace}){
 int j=entry(name,0,space);if(j>=0&&d[j].flags&Everywhere)return member?entry(name,member,space):j;
 if(!names.library())break;}
 return -1;}
 D bool named(int j,int name,int member,U space){
 return d[j].owner<0&&d[j].tag!=Impl&&d[j].space==space&&same(d[j].name,name)&&(!member==!d[j].member)&&(!member||same(d[j].member,member));}
 // A qualified type's methods are looked up only on its full path.
 D bool dottedType(int j){int x=d[j].name;return k(x-1)=='.'&&upper(x-2);}
 // priv: the same file or the namespace that has the name. A priv method: the same file.
 D bool visible(int j){return !(d[j].flags&TestName)&&(!foreign(j)||(d[j].space==home&&!d[j].member));}
 // priv in another file. The namespace may use its short name, but no path to it and no x.method() of the type.
 D bool foreign(int j){return d[j].flags&Priv&&d[j].file!=d[reads<0?~reads:reads].file;}
 D int fileOf(int byte){int a=0,b=nfiles;while(b-a>1){int m=(a+b)/2;if(files[m]<=byte)a=m;else b=m;}return a;}
};
// The native target runs the width-one std.tasks path. Its callback and
// result use one word per element, without the pool's native layout arguments.
D bool taskNative(Job&g,Decl&d){
 if(d.tag!=Fn||d.space!=StdTasksSpace)return false;
 if(d.owner>=0){
   Decl&v=g.d[d.owner];
   return v.tag==Layer&&v.arity==1&&!v.count&&!v.needs&&!v.slot&&g.eq(g.d[v.params[0]].name,"Tasks")&&
     (v.member?g.eq(v.name,"Tasks")&&g.eq(v.member,"Deterministic"):g.eq(v.name,"PoolTasks"));}
 if(!d.member)return false;
 int x=d.member;
 if(g.eq(d.name,"Task"))return g.eq(x,"join")||g.eq(x,"join_ok")||g.eq(x,"cancel")||g.eq(x,"id")||g.eq(x,"is_finished");
 if(g.eq(d.name,"CancelToken"))return g.eq(x,"wait")||g.eq(x,"wait_timeout");
 return g.eq(d.name,"ScopeFrame")&&g.eq(x,"token");}
// par_for_chunks_mut<T>(mut items: [T], chunk_len: u64, f: |u64, mut [T]| -> ()).
D bool taskChunks(Job&g,Decl&d){
 if(d.space!=StdTasksSpace||d.tag!=Fn||d.member||d.owner>=0||d.count!=3||d.needs!=1||d.fails||
    d.muts!=1||d.moves||d.generics!=1||d.ret!=Unit||!g.eq(d.name,"par_for_chunks_mut"))return false;
 int fn=d.types[2],list=d.types[0];if(g.types.kind(fn)!=FnOf||!g.types.isSlice(list)||g.types.a(list)!=Param)return false;
 int args=g.types.a(fn),next=g.types.b(args);
 return d.types[1]==U64&&g.types.kind(args)==Cons&&g.types.a(args)==U64&&next&&g.types.kind(next)==ConsMut&&
        g.types.a(next)==list&&!g.types.b(next)&&g.types.b(fn)==Unit&&g.eq(g.d[d.need[0]].name,"Tasks");}
D bool taskMap(Job&g,Decl&d){
 if(taskChunks(g,d))return true;
 if(d.space!=StdTasksSpace||d.tag!=Fn||d.member||d.owner>=0||
    d.count!=2||d.needs!=1||d.fails||d.muts||d.moves)return false;
 int fn=d.types[1],args=g.types.a(fn);
 if(g.types.kind(fn)!=FnOf||g.types.kind(args)!=Cons||g.types.b(args)||
    !g.eq(g.d[d.need[0]].name,"Tasks"))return false;
 if(d.ret==Unit&&g.types.b(fn)==Unit){
   if(!d.generics&&g.eq(d.name,"parallel_for"))return d.types[0]==U64&&g.types.a(args)==U64;
   return d.generics==1&&g.eq(d.name,"par_for")&&g.types.isSlice(d.types[0])&&
     g.types.a(d.types[0])==Param&&g.types.a(args)==Param;}
 if(d.generics==1&&g.eq(d.name,"run_workers"))
   return d.types[0]==U64&&g.types.a(args)==U64&&g.types.b(fn)==Param;
 return d.generics==2&&g.eq(d.name,"par_map")&&g.types.isSlice(d.types[0])&&
        g.types.a(d.types[0])==Param&&g.types.a(args)==Param&&g.types.b(fn)==Param+1;}
// A dotted prefix, read below the current namespace and from the root.
struct Path{
 U below=0,root=0;
 U belowType=0,rootType=0;int type=-1; // the path before its last name, when that is a type
 int only=0;            // the first name, as long as no other follows
 D void add(Job&g,int name){
 if(int j=g.meant(name);j>=0){type=g.upper(name)?name:-1;below=belowType=0;only=0;rootType=g.d[j].space;root=Names::extend(g,rootType,name);return;}
 type=g.upper(name)?name:-1;only=root?0:name;belowType=root?below:g.home;rootType=root;
 if(root){below=below?Names::extend(g,below,name):0;root=Names::extend(g,root,name);}
 else{below=g.home?Names::extend(g,g.home,name):0;root=Names::extend(g,0,name);}}
 D int find(Job&g,int name,int member=0){
 if(!root)return g.find(name,member);
 int j=below?g.entry(name,member,below):-1;
 if(j<0&&g.reads<0)j=g.beside(name,member);
 if(j<0)j=g.entry(name,member,root);
 // A.b may be declared without an item A.
 if(j<0&&!member&&type>=0){
 if(belowType)j=g.entry(type,name,belowType);
 if(j<0)j=g.entry(type,name,rootType);}
 if(j<0&&only&&g.numberName(only))j=g.entry(name,member,Names::extend(g,StdSpace,only));
 return j>=0&&g.foreign(j)?-1:j;}
};
struct Cursor:Job{
 int p;Head*owner=nullptr;int nest=0;
 U top=stackAt(); // where this worker started
 int spaces=0; // see Decl::spaces
 int self=0;   // what Self means here, or 0
 // The declaration a dotted name refers to. x is its last token.
 D int path(int&x){
 if(k(p+1)!='.'){x=expect('a');return r->error?-1:find(x);}
 int j=dottedPath();x=p-1;return j;} // behind an error, x is not looked at
 // Out of line and not unrolled: with its hash loops it is most of any function that it is inlined into.
 D __noinline__ int dottedPath(){
 Path q;
#pragma unroll 1
 while(at('a')&&k(p+1)=='.'&&k(p+2)=='a'){q.add(*this,p);p+=2;}
 int x=expect('a');if(r->error)return -1;
 return q.find(*this,x);}
 D bool at(int c){return k(p)==c;}
 D bool take(int c){if(!at(c))return false;p++;return true;}
 D bool eat(int w){if(word(p)!=w)return false;p++;return true;}
 D bool eat(const char*w){if(!eq(p,w))return false;p++;return true;}
 // A newline can replace a comma.
 D bool comma(){return take(',')||line(p);}
 D int declaredName(bool wildcard=false){
 int w=word(p);
 if(keyword::reserved(w)||(!wildcard&&w==W("_")))fail(3,p);
 return expect('a');}
 D int expect(int c){int x=p;if(!take(c))fail(3,p);return x;}
 D void skip(){if(!k(p)||t[p].mate<=p){fail(2,p);return;}p=t[p].mate+1;}
 D bool sys(const char*w){
 if(eq(p,W("std"))&&k(p+1)=='.'&&eq(p+2,"sys")&&k(p+3)=='.'&&eq(p+4,w)){p+=5;return true;}return false;}
 // With std loaded, Stdio, Env, Fs and Clock are services std declares, which a program may provide itself. x is the last token
 // that sys took. Asked where they can stand, not in sys: that would put a call at each of its uses.
 D __noinline__ bool declared(int x){
 int j=entry(x,0,StdSysSpace);return j>=0&&(d[j].tag==Service||d[j].tag==Fn);}
 bool view=false,inner=false,allowClosure=false; // the last type() had view in front, or anywhere since inner was cleared
 // A comma inside a generic argument list does not end a field default.
 // Share the expression parser's bounded lookahead so comparisons keep
 // their usual meaning. Return either the next token kind or its index.
 template<bool index> D int afterTypes(bool cons){
 if(!at('<'))return 0;
 int angle=0;
 for(int n=0,q=p;n<64;n++,q++){
 int c=k(q);
 if(c=='<')angle++;
 else if(c=='>'){if(!--angle){
 // A list is also followed by what ends a value, as in `Option.None<u64>`. An operand makes it a comparison.
 c=k(q+1);if(c=='('||c=='.')return index?q+1:c;
 bool ends=!c||c==')'||c==']'||c=='}'||c==','||c==';'||line(q+1);
 return (c=='{'&&cons)||ends?(index?q+1:ends?int(';'):c):0;}}
 else if(c=='['||c=='('){if(t[q].mate<q)return 0;q=t[q].mate;}
 else if(c!='a'&&c!='.'&&c!=','&&c!=Arrow)return 0;}
 return 0;}
 // Finds type parameter names without copying them. q is one name, the result the next, or 0.
 // Between two of them stands a comma or a line break. Behind `:`, `+` or `=` a new line goes on with the same one.
 D int nextGeneric(int q){
 for(int angle=0,from=q;k(q);q++){
 int c=k(q);
 if(c=='<')angle++;
 else if(c=='>'){if(!angle)return 0;angle--;}
 else if(c==','&&!angle)return k(q+1)=='>'?0:q+1;
 else if(c=='a'&&!angle&&q>from&&line(q)&&(k(q-1)=='a'||k(q-1)=='>'||k(q-1)==']'||k(q-1)==')'))return q;}
 return 0;}
 D int generics(){ // at <. Leaves p after >
 int n=0,q=p+1;
 for(int z=q;z&&n<=MaxFields&&!r->error;z=nextGeneric(z)){
 int w=word(z);if(k(z)!='a'||(w&&(keyword::reserved(w)||w==W("_"))))fail(3,z);
 // Behind the name come its bounds, its default, a comma or line break, or the end.
 int c=k(z+1);if(c==':'?k(z+2)!='a'&&k(z+2)!='?':c!=','&&c!='>'&&c!='='&&!line(z+1))fail(3,z+1);
 n++;}
 for(int angle=0;k(p);p++){if(at('<'))angle++;else if(at('>')&&!--angle){p++;break;}}
 if(n>MaxFields)fail(8,q);
 owner->generic=q;return n;}
 D int types_(int end,bool modes){ // comma list up to end, as a type list
 int q[MaxFields],kinds[MaxFields],n=0,l=0;
 while(!r->error&&!take(end)){
 if(n==MaxFields){fail(8,p);return 0;}
 kinds[n]=modes&&eat(W("mut"))?ConsMut:modes&&eat(W("move"))?ConsMove:Cons;
 allowClosure=modes&&kinds[n]!=ConsMut;q[n++]=type();allowClosure=false;
 if(!take(',')&&!at(end)){fail(3,p);return 0;}}
 while(n--)l=made(kinds[n],q[n],l);
 return l;}
 D int made(int kind,int a,int b=0){int ty=types.make(kind,a,b);if(!ty)fail(8,p);return ty;}
 D int arrow(int params){
 int fn=made(FnOf,params,type());
 if(eq(p,W("from"))&&k(p+1)=='{'){p++;skip();}
 if(eat(W("fails"))){if(!eat("E"))fail(3,p);fn=made(Failing,fn,made(Cons,RowE));}
 return fn;}
 // Most types are one scalar name. Those need neither a call nor its stack frame.
 D int type(){
 Token a=t[p];
 if(a.k=='a'&&a.len<=3&&k(p+1)!=Arrow){int ty=scalarName(s+a.pos,a.len);if(ty){p++;view=false;return ty;}}
 return compound();}
 D __noinline__ int compound(){
 if(at('a')&&t[p].mate<=TypeToken){view=false;return TypeToken-t[p++].mate;}
 if(++nest>40||stackLow(top)){fail(8,p);return 0;}
 bool borrowed=false,closed=false,canClose=allowClosure;allowClosure=false;int ty=0,x=p;
 while(eq(p,W("view"))&&!line(p+1)&&(k(p+1)=='a'||k(p+1)=='('||k(p+1)=='[')){p++;borrowed=inner=true;}
 if(take('(')){
 int l=types_(')',true);
 if(at(Arrow)){if(!canClose)fail(4,x);p++;ty=arrow(l);closed=true;}
 else if(!l)ty=Unit;
 else{
 for(int q=l;q;q=types.b(q))if(types.kind(q)!=Cons||types.isClosure(types.a(q)))fail(3,x);
 ty=types.b(l)||k(p-2)==','?made(TupleOf,l):types.a(l);}}
 else if(take('[')){
 int e=type();
 if(take(';')){
 int y=expect('0'),len=0;if(!k(y))return 0;
 for(int j=0;j<t[y].len;j++){char z=s[t[y].pos+j];if(z=='_')continue;if(z<'0'||z>'9'||len>50000000){fail(4,y);return 0;}len=len*10+z-'0';}
 ty=made(ArrayOf,e,len);
 }else ty=made(SliceOf,e);
 expect(']');}
 else if(at('|')||at(Or)){
 if(!canClose)fail(4,x);
 int l=take(Or)?0:(p++,types_('|',true));
 if(take(Arrow))ty=arrow(l);else{ty=made(FnOf,l,Unit);
 if(eat(W("fails"))){if(!eat("E"))fail(3,p);ty=made(Failing,ty,made(Cons,RowE));}}
 closed=true;}
 else if(at('a')){
 Token a=t[p];
 ty=a.len<=3?scalarName(s+a.pos,a.len):0;
 if(ty)p++;
 else if(eq(p,W("bool"))){p++;ty=Bool;}
 else if(eq(p,W("buf"))&&k(p+1)=='<'){p+=2;ty=made(BufOf,type());expect('>');}
 else if(eq(p,"simd")&&k(p+1)=='<'){p+=2;int e=type();expect(',');int n=0,lx=expect('0');if(k(lx))for(int j=0;j<t[lx].len;j++)n=n*10+s[t[lx].pos+j]-'0';if(n!=2&&n!=4&&n!=8&&n!=16&&n!=32&&n!=64)fail(4,lx);expect('>');ty=made(SimdOf,e,n);}
 else if(self&&eq(p,W("Self"))){p++;ty=self;}
 else if(eq(p,W("fn"))&&k(p+1)=='('){p+=2;int l=types_(')',true);ty=made(BareFnOf,l,take(Arrow)?type():Unit);closed=true;}
 else{
 int n=0;
 if(owner)for(int q=owner->generic;q;q=nextGeneric(q),n++)if(same(q,p)){p++;ty=Param+n;break;}
 if(!ty){
 int last=p,j=path(last);
 if(j<0||(d[j].tag!=Struct&&d[j].tag!=Enum&&d[j].tag!=Refined)){fail(4,last);return 0;}
 ty=Named+j;if(ty>=Composite)fail(8,x);
 int want=d[j].generics,l=0;
 if(take('<')){l=types_('>',false);n=0;for(int q=l;q;q=types.b(q))n++;}else n=0;
 if(n!=want)fail(4,x);
 // The prelude types have kinds of their own.
 if(!r->error&&(j==OptionItem||j==ResultItem))ty=j==OptionItem?made(OptionOf,types.a(l)):made(ResultOf,types.a(l),types.a(types.b(l)));
 else if(l)ty=made(Instance,ty,l);}}}
 else fail(3,p);
 nest--;
 if(!closed&&!r->error&&take(Arrow)){if(!canClose)fail(4,x);ty=arrow(ty==Unit?0:made(Cons,ty));}
 view=borrowed;return ty;}
};
D int operation(Job&g,int owner,int name);
D int attributesFrom(Job&g,int j);
D int derived(Job&g,int q);
#include "traits.cuh"
// Blood consumes a label as a name, including contextual words and escaped keywords.
D bool attrName(Cursor&c,int x){
 if(c.k(x)!='a'||c.t[x].len>128)return false;
 switch(c.word(x)){
 case W("_"):case W("namespace"):case W("priv"):case W("fn"):case W("struct"):case W("enum"):
 case W("const"):case W("test"):case W("requires"):case W("ensures"):case W("mut"):case W("move"):
 case W("let"):case W("if"):case W("else"):case W("match"):case W("loop"):case W("for"):
 case W("continue"):case W("while"):case W("return"):case W("break"):case W("Self"):
 case W("true"):case W("false"):return false;}
 int q=c.t[x].pos;
 return (q>=2&&c.s[q-2]=='r'&&c.s[q-1]=='#')||!(c.eq(x,"recur")||c.eq(x,"region")||c.eq(x,"self"));}
// An integer without a suffix: digits alone, or digits behind 0x, 0o or 0b.
D bool plainInteger(Cursor&c,int x){
 const char*s=c.s+c.t[x].pos;int n=c.t[x].len;
 auto digit=[](char z){return z>='0'&&z<='9';};
 bool based=n>2&&(s[1]=='x'||s[1]=='o'||s[1]=='b')&&s[0]=='0';
 for(int j=based?2:0;j<n;j++)if(based?s[j]=='u'||s[j]=='i'||s[j]=='.':!digit(s[j])&&s[j]!='_')return false;
 return true;}
// The value of an attribute's argument: a text without holes, a bool, an integer, .Variant, or the name of a declaration.
// A name that stands alone, as in @Show(short), is free.
D __noinline__ void attributeValue(Cursor&c,bool alone){
 int deep=0;while(c.take('('))deep++;
 int x=c.p;
 if(c.take('"')){
 if(c.at(Text)){
 Token v=c.t[c.p];const char*q=c.s+v.pos;
 if(v.mate>1)c.fail(3,c.p); // b".." or c".."
 // $name is a hole inside the text, $$ a plain $. A raw text, whose mate is 1, has neither. That of a plain one is -1.
 if(v.mate<0)for(int j=0;j+1<v.len;j++){
 if(q[j]=='\\'||(q[j]=='$'&&q[j+1]=='$'))j++;
 else if(q[j]=='$'&&(q[j+1]=='_'||((q[j+1]|32)>='a'&&(q[j+1]|32)<='z'))){c.fail(3,c.p);break;}}
 c.p++;}
 c.expect('"');}
 else if(c.take('.')){c.expect('a');if((c.at('(')||c.at('.'))&&!c.line(c.p))c.fail(3,c.p);}
 else if(c.take('-')||c.at('0')){int q=c.expect('0');if(!c.r->error&&!plainInteger(c,q))c.fail(3,q);}
 else if(c.eq(x,W("true"))||c.eq(x,W("false"))||c.eq(x,"self"))c.p++;
 else if(!attrName(c,x))c.fail(3,x);
 else if(alone)c.p++;
 else{
 // Without std, a path may lead to what only std declares.
 bool open=!c.names.library()&&!c.keeps()&&c.k(x+1)=='.';int last;
 if(c.path(last)<0&&!open)c.fail(10,x);}
 while(deep--&&!c.r->error)c.expect(')');}
// The arguments of an attribute, `name: value` or a name alone. The first may also be a value, and each one of a @tag.
D __forceinline__ void attributeArguments(Cursor&c,bool values=false){
 int end=c.t[c.p].mate;c.p++;
 for(bool first=true;c.p<end&&!c.r->error;first=false){
 if(c.at('a')&&!c.eq(c.p,W("true"))&&!c.eq(c.p,W("false"))&&c.k(c.p+1)==':'){
 if(!attrName(c,c.p)){c.fail(3,c.p);return;}
 c.p+=2;attributeValue(c,false);}
 else if(first||values||c.at('a'))attributeValue(c,true);
 else c.fail(3,c.p);
 if(c.p<end&&!c.comma())c.fail(3,c.p);}
 c.expect(')');}
// The arguments of @deriver before a trait: paths, and lists in brackets, each with or without `name:`. What they name is
// looked up where a derive runs.
D __noinline__ void deriverArguments(Cursor&c){
 int end=c.t[c.p].mate;c.p++;
 while(c.p<end&&!c.r->error){
 if(c.at('a')&&c.k(c.p+1)==':')c.p+=2;
 if(c.at('['))c.skip();
 else{c.expect('a');while(!c.r->error&&c.take('.'))c.expect('a');}
 if(c.p<end&&!c.comma())c.fail(3,c.p);}
 c.expect(')');}
// A field alignment is one unsigned decimal literal, optionally parenthesized.
D __noinline__ int fieldAlignment(Job&g,int p){
 if(g.k(p)!='('||g.line(p))return 0;
 int end=g.t[p].mate;
 if(end<=p+1)return 0;
 if(g.k(end-1)==',')end--;
 p++;
 while(p<end&&g.k(p)=='('&&g.t[p].mate==end-1){p++;end--;}
 if(p+1!=end||g.k(p)!='0')return 0;
 Token n=g.t[p];U v=0;
 for(int q=n.pos;q<n.pos+n.len;q++){
 if(g.s[q]=='_')continue;
 unsigned digit=g.s[q]-'0';
 if(digit>9)return 0;
 v=10*v+digit;if(v>(1u<<29))return 0;}
 return v&&(v&(v-1))==0?int(v):0;}
// @a.b(..) any number of times. The name is that of a declaration. Names are not checked in std, nor is @ptr of
// an extern service. Without std, a name that nothing declares may be std's. `one` stops behind the first
// attribute, whose name the caller has checked. None may name `own`, the declaration it stands in or before.
D __noinline__ void attributes(Cursor&c,int own,bool one=false){
 bool aligned=false;
 while(c.take('@')&&!c.r->error){
 if(!one&&own>=0&&c.d[own].tag==Struct&&c.eq(c.p,"align")&&c.k(c.p+1)!='.'){
 if(aligned||!fieldAlignment(c,c.p+1)){c.fail(3,c.p);return;}
 aligned=true;c.p++;c.skip();continue;}
 int x=c.p,last,to=c.path(last);if(c.r->error)return;
 if(to>=0&&to==own){c.fail(5,x);return;}
 if(to<0&&!one&&c.names.library()&&!c.keeps()&&!(c.eq(x,"ptr")&&c.p==x+1)){c.fail(10,x);return;}
 if(c.at('(')&&!c.line(c.p))attributeArguments(c);
 if(one)return;}}
// A value that some other worker parses. It ends at a comma, the closing bracket, or a line that
// starts the next field.
D int skipValue(Cursor&c){
 int x=c.p;
 while(c.k(c.p)&&!c.at(',')&&!c.at('}')&&!c.at(')')&&!(c.line(c.p)&&(c.at('@')||(c.at('a')&&(c.k(c.p+1)==':'||c.eq(c.p,W("pub"))||c.eq(c.p,W("priv"))))))){
 if(c.at('<')){
 int end=c.afterTypes<true>(true);
 // Blood requires closed defaults. A bare comparison is not one.
 if(!end){c.fail(5,c.p);return x;}
 c.p=end;continue;}
 if(c.t[c.p].mate>c.p&&!c.at('0'))c.skip();else c.p++;}
 if(c.p==x)c.fail(3,x);
 return x;}
// Everything between two declarations: namespaces, tests and visibility.
D void between(Cursor&c,int stop){
 while(c.p<stop&&!c.r->error){
 if(c.eat(W("namespace"))){c.spaces=c.expect('a');while(c.take('.'))c.expect('a');
 if(!c.take(';')&&c.p<c.r->nt&&!c.line(c.p))c.fail(3,c.p);continue;}
 if(c.take('@')){c.expect('a');while(c.take('.'))c.expect('a');if(c.at('(')&&!c.line(c.p))c.skip();if(c.p>=c.r->nt)c.fail(3,c.p);continue;}
 if(c.p<stop&&stop<c.r->nt&&c.p>=stop-3&&!c.line(c.p+1)&&(c.eat(W("pub"))||c.eat(W("priv"))||c.eat(W("linear"))||(c.k(stop)&&c.eq(stop,W("service"))&&(c.eq(c.p,"shareable")||c.eq(c.p,"extern"))&&++c.p)))continue;
 c.fail(5,c.p);
 while(c.p<stop){
  if(c.at('(')||c.at('[')||c.at('{')){c.skip();continue;}
  if(c.eat(W("namespace"))&&c.at('a')){c.spaces=c.p++;while(c.take('.')&&c.at('a'))c.p++;continue;}
  c.p++;}
 return;}
 if(c.p!=stop)c.fail(5,stop);}
// Attributes and visibility before an operation.
D void marks(Cursor&c){
 // Not attributes(): the address of the cursor would put the item worker's state on the stack.
 while(c.take('@')&&!c.r->error){c.expect('a');while(c.take('.'))c.expect('a');if(c.at('(')&&!c.line(c.p))c.skip();}
 if(c.k(c.p)&&c.word(c.p+1)==W("fn")&&!c.eat(W("pub")))c.eat(W("priv"));}
// Whether the operation whose fn is at j, or the attributes and visibility before it, starts a line.
D __noinline__ bool parted(Job&g,int j,int first){
 for(;j>first;){
 if(g.line(j))return true;
 int m=g.k(j-1)==')'?g.t[j-1].mate:j;
 if(g.eq(j-1,W("priv"))||g.eq(j-1,W("pub")))j--;
 else if(m>first+2&&g.k(m-1)=='a'&&g.k(m-2)=='@')j=m-2;
 else return false;}
 return false;}
// Whether this service of the part being compiled is declared `extern service`.
D bool externAt(Job&g,int j){
 return g.eq(j,"extern")||(g.eq(j,"shareable")&&g.eq(j-1,"extern"));}
D bool isExtern(Job&g,int service){return externAt(g,g.heads[service]-1);}
// Where the attributes before the keyword at j start.
D __noinline__ int attributesFrom(Job&g,int j){
 for(;;){
 int at=(g.k(j-1)==')'?g.t[j-1].mate:j)-2;
 while(at>1&&g.k(at)=='.')at-=2;
 if(at<0||g.k(at)!='@')return j;
 j=at;}}
// One @target lists alternatives. The service and operation masks meet in signatures.
D int targetSystems(Job&g,int at,int previous){
 int p=at+2,mask=0;
 if(!previous&&g.k(p)=='('){
 int end=g.t[p].mate;
 for(p++;p<end;){
 if(end-p<5||!g.eq(p,"os")||(g.k(p+1)!=':'&&g.k(p+1)!='=')||
    g.k(p+2)!='"'||g.k(p+3)!=Text||g.k(p+4)!='"')break;
 int bit=g.eq(p+3,"linux")?1:g.eq(p+3,"macos")?2:g.eq(p+3,"windows")?4:g.eq(p+3,"wasm")?8:0;
 if(!bit)break;
 mask|=bit;p+=5;
 if(p<end){if(g.k(p)==',')p++;else if(!g.line(p))break;}}
 if(mask&&p==end)return mask;}
 g.fail(5,at);return 0;}
// Only application extern operations need this. Read both lists from immutable
// tokens, since the service and its operations have separate workers.
D __noinline__ void externTarget(Job&g,Decl&d){
 int mask=15;
 for(int level=0;level<2;level++){
 int j=level?g.heads[d.owner]:d.name-1;
 while(g.eq(j-1,W("pub"))||g.eq(j-1,W("priv"))||g.eq(j-1,"extern")||g.eq(j-1,"shareable"))j--;
 int systems=0;
 for(int a=attributesFrom(g,j);a<j;a++){
 if(g.k(a)=='(')a=g.t[a].mate;
 else if(g.k(a)=='@'&&g.eq(a+1,"target")&&g.k(a+2)!='.')systems=targetSystems(g,a,systems);}
 if(systems)mask&=systems;}
 if(!mask)g.fail(5,d.name);
 else if(!(mask&1))d.flags|=OtherTarget;}
// The flag of a derived trait, by its last word.
D int derived(Job&g,int q){return g.eq(q,"Copy")?Copied:g.eq(q,"Eq")?DeriveEq:g.eq(q,"Ord")?DeriveOrd:g.eq(q,"Show")?DeriveShow:g.eq(q,"Hash")?DeriveHash:g.eq(q,"BitFlags")?DeriveBits:0;}
// Reads visibility, linear and attributes backwards from a declaration keyword.
D int modifiers(Job&g,int j,Head&d){
 const int keyword=j,ops=d.ops;
 int flags=0;bool listed=false,marked=false,overflow=false;
 for(j--;j>=0;){
 int bit=g.eq(j,W("pub"))?Pub:g.eq(j,W("priv"))?Priv:g.eq(j,W("linear"))?Linear:0;
 if(bit){if(marked)g.fail(3,j);flags|=bit;j--;continue;} // attributes come first
 if(g.k(j)=='a'&&(g.eq(j,"extern")||g.eq(j,"shareable"))){j--;continue;}
 int m=g.k(j)==')'?g.t[j].mate:j+1;
 if(m<2||g.k(m-1)!='a')break;
 int at=m-2;while(at>1&&g.k(at)=='.')at-=2;
 if(g.k(at)!='@')break;
 if(marked||at!=m-2||!g.eq(keyword,W("fn"))||!(g.eq(m-1,"overflow")||(m>j&&(g.eq(m-1,"inline")||g.eq(m-1,"cold")))))flags|=Attributed;
 marked=true;
 if(g.base&&at==m-2&&g.eq(m-1,"target")&&g.eq(keyword,W("service"))&&(!ops||!externAt(g,keyword-1)))g.fail(5,at);
 if(g.eq(m-1,W("derive"))){
 // One list of paths, with a comma or a new line between two of them.
 bool next=true,custom=false;if(m>=j-1||listed)g.fail(m>=j-1?3:7,m-1);
 listed=true;
 for(int q=m+1;q<j;q++){
 if(!next&&g.k(q)==','){next=true;continue;}
 if(g.k(q)!='a'||!(next||g.line(q))){g.fail(3,q);break;}
 int start=q;
 while(g.k(q+1)=='.'&&g.k(q+2)=='a')q+=2;
  int trait=derived(g,q);
  if(flags&trait)g.fail(7,q);
  // A path that is not std's may end in the same word, see ownDerives().
  if(!trait||(q>start&&!g.eq(start,W("std"))))custom=true;
  flags|=trait?trait:DeriveOther;next=false;}
 if(custom&&(d.tag==Struct||d.tag==Enum)){
  d.io=m;
  atomicOr(&g.r->shared->features,FeatureDeriveSlots);}}
 if(at==m-2&&g.eq(m-1,"deriver")&&d.tag==Trait&&m<j)d.io=m;
 if(at==m-2&&g.eq(m-1,"prelude"))flags|=Everywhere;
 if(at==m-2&&g.eq(m-1,"align"))flags|=CustomLayout;
 if(at==m-2&&g.eq(m-1,"repr")){
 flags|=CustomLayout;
 bool joined=false;for(int q=m+1;q<j;q++)joined|=g.eq(q,"union");
 flags|=g.eq(m+1,"transparent")?Bare:g.eq(m+1,"C")&&!joined?LikeC:0;}
 if(at==m-2&&g.eq(m-1,"inline")&&!(g.k(m)=='('&&g.eq(m+1,"never")))flags|=InlineHint;
 if(at==m-2&&g.eq(m-1,"overflow")){
 int lo=m+1,hi=j-(g.k(j-1)==',');
 while(lo<hi&&g.k(lo)=='('&&g.t[lo].mate==hi-1){lo++;hi--;}
 bool wrap=g.eq(lo,"wrap");
 if(hi!=lo+1||g.k(lo)!='a'||(!wrap&&!g.eq(lo,"trap")))g.fail(3,m-1);
 else if(overflow&&wrap!=bool(flags&Wraps))g.fail(7,m-1);
 if(wrap)flags|=Wraps;
 overflow=true;}
 j=at-1;}
 return flags;}
#define WORK INDEX+g.base;TASK
#define TASK Report localReport;if(i>=g.r->nf||!g.worker(localReport))return;Decl&d=g.d[i];if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}((void)0)
// Behind the first part of a dotted name. On a method the part before the last is a type when it starts with a
// capital, as in Vec.push and std.Vec.push. assign turns the parts before that into a namespace.
D __noinline__ void declaredPath(Cursor&c,Head&d){
 int last=d.name,before=0;
 while(c.take('.')){before=last;last=c.expect('a');if(c.r->error)return;}
 // M.Key is Key in namespace M. Its method M.Key.raw is raw on Key in that same namespace.
 if(d.tag!=Struct&&d.tag!=Enum&&c.upper(before)){d.name=before;d.member=last;}else d.name=last;}
// Discover direct layout and type-id queries in signatures, before any caller is parsed.
// Low 16 bits: layout parameters; high 16 bits: type-id parameters.
D __noinline__ unsigned layoutMask(Cursor&c,const Head&h){
 unsigned mask=0,tmask=0;
 for(int p=h.body+1;p+3<h.end;p++){
 if(c.k(p)!='<'||c.k(p-1)!='a')continue;
 bool lay=c.k(p+1)=='a'&&c.k(p+2)=='>'&&(c.eq(p-1,"size_of")||c.eq(p-1,"align_of"));
 bool tid=!lay&&(c.eq(p-1,"mem_type_id_lo")||c.eq(p-1,"mem_type_id_hi")||c.eq(p-1,"hot_type_id_lo")||c.eq(p-1,"hot_type_id_hi")||c.eq(p-1,"hot_state_abi_lo")||c.eq(p-1,"hot_state_abi_hi")||c.eq(p-1,"type_id_lo")||c.eq(p-1,"type_id_hi")||c.eq(p-1,"same_type"));
 if(!lay&&!tid)continue;
 int depth=0;
 for(int a=p+1;a<h.end;a++){
 int ka=c.k(a);
 if(ka=='<'){depth++;continue;}
 if(ka=='>'){if(!depth)break;depth--;continue;}
 if(depth||ka!='a'||(c.k(a+1)!=','&&c.k(a+1)!='>'))continue;
 int j=0;
 for(int q=h.generic;q&&j<MaxFields;q=c.nextGeneric(q),j++)
 if(c.same(q,a)){(lay?mask:tmask)|=1u<<j;break;}}}
 return mask|(tmask<<16);}
// Test titles share the namespace of ordinary declarations. Only the item worker
// consumes this title, so compact its decoded bytes into its own GPU source span.
// The opening token becomes the name. Body offsets and host input stay intact.
// Return the closing quote index. Passing the cursor by address would spill the
// whole item worker's parser state on every declaration, including ordinary fns.
D __noinline__ int testTitle(Token*t,char*s,Report*r,int name,int stop){
 Token&title=t[name];
 int start=title.pos+title.len,out=start,p=name+1;
 while(p<stop&&t[p].k!='"'){
 Token part=t[p++];
 bool hole=part.k==Hole;
 if(hole){
 if(part.mate<p||part.mate>=stop){r->reduce(2,part.pos);return stop;}
 p=part.mate+1;}
 int end=hole?t[p-1].pos+1:part.pos+part.len;
 for(int j=part.pos;j<end;){
 int ch=(unsigned char)s[j++];
 if(!hole&&part.mate!=1){
 if(ch==92){
 j=literal::escape(s,j-1,end,ch);
 if(j<0){r->reduce(1,part.pos);return stop;}
 if(ch>=128){
 int more=ch<2048?1:ch<65536?2:3;
 s[out++]=(more==1?192:more==2?224:240)|(ch>>(6*more));
 while(more--)s[out++]=128|((ch>>(6*more))&63);
 continue;}}
 else if(ch=='$'&&j<end&&s[j]=='$')j++;}
 s[out++]=char(ch);
 }}
 title.pos=start;title.len=out-start;
 return p;}
// Each worker owns the tokens from its head to the next one, so together they check the whole file.
D __forceinline__ void item(Job&g,int i,Head&d){
 int first=g.heads[i],next=i+1;bool nested=first<0;if(nested)first=~first;
 Cursor c{g,first};
 if(!nested)while(next<g.r->nf&&g.heads[next]<0)next++;
 d.ops=next-i-1;
 int stop=next>=g.r->nf?g.r->nt:g.heads[next]<0?~g.heads[next]:g.heads[next];
 if(i==g.base){Cursor lead{g,g.from};between(lead,first);if(lead.spaces)atomicMax(&g.r->shared->lead,lead.spaces);}
 switch(g.word(first)){
 case W("fn"):d.tag=Fn;break;case W("struct"):d.tag=Struct;break;case W("enum"):d.tag=Enum;break;
 case W("service"):d.tag=Service;break;case W("trait"):d.tag=Trait;break;case W("impl"):d.tag=Impl;break;
 case W("test"):case W("prop"):d.tag=Test;break;case W("const"):d.tag=Const;break;case W("type"):d.tag=Refined;break;
 default:d.tag=Layer;}
 c.p=first+1;
 d.flags=nested?0:modifiers(g,first,d);c.owner=&d;
 if(nested){
 int j=i-1;while(j>=g.base&&g.heads[j]<0&&i-j<=MaxOps)j--;
 if(j<g.base||g.heads[j]<0){g.fail(8,first);return;}
 int head=g.heads[j];
 bool impl=g.eq(head,W("impl"));
 if(g.eq(head,W("service"))||g.eq(head,W("trait")))d.tag=Sig;else if(!impl&&!g.eq(head,W("layer"))){g.fail(5,first);return;}
 if(impl&&g.k(head+1)=='<'){int back=c.p;c.p=head+1;d.generics=c.generics();c.p=back;}
 // Only the service or trait says who may call its operations.
 if(d.tag!=Sig&&g.eq(first-1,W("priv"))){g.fail(3,first-1);return;}
 int keyword=first-(g.eq(first-1,W("pub"))||g.eq(first-1,W("priv")));
 int start=attributesFrom(g,keyword);
 if(start<keyword&&(g.eq(start-1,W("pub"))||g.eq(start-1,W("priv")))){g.fail(3,start-1);return;}
 d.owner=j;d.slot=i-j-1;}
 if(d.tag==Test){
 d.flags|=TestName;d.name=c.expect('"');
 if(!c.r->error){c.p=testTitle(c.t,c.s,c.r,d.name,stop);c.expect('"');}
 if(!c.at('{')&&!c.at('('))c.fail(3,c.p);
 }else d.name=d.tag==Impl?first:c.word(c.p)?c.declaredName():c.expect('a');
 bool dotted=!nested&&c.at('.');
 if(dotted){Cursor q=c;q.owner=nullptr;Head e=d;declaredPath(q,e);c.p=q.p;d.name=e.name;d.member=e.member;} // a copy, so that c can stay in registers
 d.begin=c.p;if(d.tag!=Service&&d.tag!=Layer&&c.at('<')){if(nested)g.fail(5,c.p);d.generics=c.generics();}
 if(d.tag==Trait&&!c.at('{'))g.fail(3,c.p);
 if((d.tag==Fn||d.tag==Sig||d.tag==Test)&&c.at('('))c.skip(); // a default may hold a brace
 if(d.tag==Const||d.tag==Refined){
 int self=0; // the first one, in the rule of a refined type
 // The value runs to the next item or its attributes. The parser checks that it ends there.
 int from=d.tag==Const?0:W("where");
 while(c.p<stop&&(from?g.word(c.p)!=from:!c.at('=')))c.p++;
 d.body=++c.p;
 while(c.p<stop){
 int w=g.word(c.p),open=g.k(c.p);
 if(c.p>d.body&&(open==';'||((open=='@'||w==W("pub")||w==W("priv")||w==W("linear")||w==W("namespace"))&&c.line(c.p))))break;
 int last=(open=='('||open=='['||open=='{')?max(c.p,g.t[c.p].mate):c.p;
 // A refined rule can mention self only inside a call or a group.
 if(from&&!self)for(int j=c.p;j<=last;j++)if(g.k(j)=='a'&&g.eq(j,"self")){self=j;break;}
 c.p=last;
 c.p++;}
 if(from&&!self)g.fail(4,d.name);
 g.d[i].fields[0]=self;
 if(c.p==d.body){g.fail(3,c.p);return;}
 d.end=c.p;if(!c.take(';')&&c.p<g.r->nt&&!c.line(c.p))g.fail(3,c.p); // the next item needs a line of its own
 }else for(int inner=0;c.p<stop&&!g.r->error;){ // inner: braces to come of an if or match in a rule
 Token at=g.t[c.p]; // one load for every test below
 if(at.k=='{'){
 if(!inner)break;
 inner--;c.skip();
 if(g.eq(c.p,W("else"))){c.p++;inner+=c.at('{');}
 continue;}
 int word=at.k=='a'&&at.mate<-1?-1-at.mate:0;
 if(!word&&at.k!='='&&at.k!='}'&&at.k!=';'&&at.k!='@'){if(at.k=='('&&d.rules)c.skip();else c.p++;continue;} // a rule may hold a brace
 if(word==W("requires")||word==W("ensures")){
 if(!d.rules)d.rules=c.p;
 c.p++;if(word==W("ensures")&&c.at('{'))c.skip();
 continue;}
 if(d.rules&&(word==W("if")||word==W("match")))inner++;
 if(!d.rules&&(word==W("needs")||word==W("fails")||word==W("from"))){c.p++;if(c.at('{'))c.skip();continue;}
 if(d.tag==Fn&&!nested&&at.k=='='&&g.k(c.p+1)=='@'&&g.eq(c.p+2,W("intrinsic"))&&g.k(c.p+3)=='('&&g.k(c.p+5)==Text){
 d.intrinsic=c.p+5;d.body=c.p;c.p+=3;c.skip();d.end=c.p;c.take(';');break;}
 if(d.tag==Sig&&(at.k=='}'||at.k==';'||at.k=='@'||word==W("priv")||word==W("pub")))break; // the next operation's marks end this one
 if(d.tag==Sig&&at.k=='='&&g.k(c.p+1)=='"'&&g.k(c.p+2)==Text){d.intrinsic=c.p+2;c.p+=4;break;}
 c.p++;}
 if(d.tag==Sig){
 // Bound by an attribute instead of a symbol. No call of it is possible yet.
 if(!d.intrinsic&&isExtern(g,d.owner)&&(g.k(first-1)==')'||g.k(first-2)=='@'||g.eq(first-1,W("priv"))))d.intrinsic=d.name;
 if(!d.intrinsic&&c.at('{')){d.body=c.p;c.skip();}
 d.end=c.p;
 if(!d.body&&!c.take(';')&&!c.at('}')&&!parted(g,c.p,first))g.fail(3,c.p);
 }else if(!d.intrinsic&&d.tag!=Const&&d.tag!=Refined){
 if(c.p>=stop){g.fail(2,c.p);return;}
 d.body=c.p;c.skip();d.end=c.p;
 if(d.tag==Layer&&g.k(d.begin)=='='&&!c.take(';')&&c.p<g.r->nt&&!c.line(c.p))g.fail(3,c.p);} // a group ends like a const
 if(!nested){between(c,stop);d.spaces=c.spaces;}
 else marks(c);
 if(nested&&!g.r->error&&c.p!=stop&&!(c.at('}')&&g.t[c.p].mate<first)&&!(d.tag==Fn&&(g.word(c.p)==W("let")||g.word(c.p)==W("defer")||g.word(c.p)==W("errdefer")||c.at(Range))))g.fail(5,c.p); // see layerState
 if(d.tag==Fn&&!nested&&!dotted&&g.eq(d.name,"main")){atomicMax(&g.r->shared->entry,i);atomicMax(&g.r->shared->main,d.end-d.begin);}}
// Every member is written with a token of its own, so the first token of an item says where
// its members go, without a count. fields has twice the room, see indexMembers().
constexpr int MemberLists=5;
D void place(Decl&d,const Head&h,int*pool,int first){
 int n=max(h.end-first,0);int*far=pool+MemberLists*(size_t)first;
 d.fields.far=far;far+=2*(size_t)n;
 for(Members*m:{&d.types,&d.params,&d.labels}){m->far=far;far+=n;}}
// The pool moved while a library is kept.
KERNEL void rebase(Decl*d,long long by,int n){
 INDEX;if(i<n)for(Members*m:{&d[i].fields,&d[i].types,&d[i].params,&d[i].labels})m->far+=by;}
// The last namespace declared between top-level item i, which failed, and the next one, or 0. item() may have returned
// before it came to between(), and the items behind would be taken for some other namespace's.
D __noinline__ int spaceBehind(Job&g,int i){
 int p=g.heads[i],next=i+1,found=0;if(p<0)return 0;
 while(next<g.r->nf&&g.heads[next]<0)next++;
 for(const int stop=next<g.r->nf?g.heads[next]:g.r->nt;p<stop;p++){
 if(g.word(p)==W("namespace")&&g.line(p)&&g.k(p+1)=='a')found=p+1;
 else if(int m=g.k(p)=='{'||g.k(p)=='('||g.k(p)=='['?g.t[p].mate:0;m>p&&m<stop)p=m;}
 return found;}
KERNEL void items(Job g,int*pool){
 INDEX+g.base;if(i>=max(g.base+1,g.r->nf))return; // most workers have no item, and leave after one load
 Report localReport;if(!g.worker(localReport,false))return;
 if(g.r->nf==g.base){g.fail(6,g.from);return;}
 Head d={};d.owner=-1; // built in registers and stored once, at the end
 // Others may read an item of the library even if it fails.
 U*failure=&g.d[i].failure;if(g.keeps()){g.d[i]={};localReport.own=failure;}
 item(g,i,d);
 if(localReport.error&&!d.spaces)d.spaces=spaceBehind(g,i);
 // A linear declaration is already marked. Only its containers need propagation.
 if(d.flags&Linear)atomicOr(&localReport.shared->features,HasLinearType);
 else if(d.tag==Enum||d.tag==Struct||d.tag==Refined)atomicOr(&localReport.shared->features,HasPayloadTypes);
 if(d.tag==Fn&&d.generics&&d.owner<0&&!d.intrinsic)atomicOr(&localReport.shared->features,FeatureLayouts);
 if(g.base&&(d.tag==Struct||d.tag==Enum)&&!d.generics)atomicOr(&localReport.shared->features,LocalCloneTarget);
 // Rules containing neither calls nor equality need no helper certificates.
 if((d.rules||d.tag==Refined)&&!localReport.error){
 int end=d.rules?d.body:d.end;
 for(int j=d.rules?d.rules:d.body;j<end;j++){
 int k=g.k(j);
 if(k=='('||k==Eq||k==Ne){atomicOr(&localReport.shared->features,FeatureLaws);break;}}}
 // A header with more than MaxFields parameters is longer than 64 tokens.
 int first=g.heads[i];if(first<0)first=~first;
 if(d.tag==Struct||d.tag==Enum||((d.tag==Fn||d.tag==Sig)&&(d.generics||(d.body?d.body:d.end)-first>64)))place(g.d[i],d,pool,first);
 if(g.keeps())d.failure=*failure;
 g.d[i].facts=0;(Head&)g.d[i]=d;}
// The operation of a service or layer with this name, or -1.
D int operation(Job&g,int owner,int name){
 for(int j=owner+1;j<=owner+g.d[owner].ops;j++)if(g.same(g.d[j].name,name))return j;
 return -1;}
// The place of service s in the needs of d, where it is added if it is not there yet.
D int needed(Cursor&c,Decl&d,int s,int x){
 for(int j=0;j<d.needs;j++)if(d.need[j]==s)return j;
 if(d.needs==MaxServices){c.fail(8,x);return 0;}
 d.need[d.needs]=s;return d.needs++;}
// A group in needs stands for the services it lists, those its layers provide and those of the groups in it.
// Another worker may be reading the group or its layers now, so their members are read from the source again.
D __noinline__ void needGroup(Cursor&c,Decl&d,int group,int x){
 int open[MaxFields],left=1,walked=0;open[0]=group;
 int p=c.p,reads=c.reads;U home=c.home;
 while(left&&!c.r->error){
 int s=open[--left];
 // A group that holds itself is refused, and so is one with more members than any provide can take.
 if(++walked>64){c.p=p;c.fail(9,x);break;}
 c.enter(s);c.p=c.d[s].begin;
 bool all=c.take('=');
 if(all)c.expect('{');
 else{if(c.at('('))c.skip();c.expect(':');}
 while(!c.at('}')&&!c.r->error){
 int back=c.p,io=!all?0:c.sys("Stdio")?1:c.sys("Env")?2:c.sys("Fs")?4:c.sys("Clock")?8:c.sys("Host")?15:0;
 if(io&&(c.declared(c.p-1)||c.at('.'))){c.p=back;io=0;}
 if(io)d.io|=io;
 else{
 int y,j=c.path(y);if(c.r->error)break;
 int tag=j<0?-1:c.d[j].tag;
 if(tag==Service)needed(c,d,j,x);
 else if(!all||(tag!=Layer&&tag!=Group)){c.fail(9,y);break;}
 else if(left==MaxFields){c.fail(8,x);break;}
 else open[left++]=j;}
 if(all?!c.comma():!c.take(','))break;}}
 c.p=p;c.home=home;c.reads=reads;}
D void needs(Cursor&c,Decl&d){
 if(!c.eat(W("needs")))return;
 c.expect('{');
 int groups[MaxServices],held=0;
 unsigned named=0; // bit i: need[i] was named itself. What a group brought along may be named again
 // The row may be empty. A comma or a line break ends an entry, also the last one.
 while(!c.at('}')&&!c.r->error){
 int back=c.p,io=c.sys("Stdio")?1:c.sys("Env")?2:c.sys("Fs")?4:c.sys("Clock")?8:c.sys("Host")?15:0; // see lower_sys.cuh
 if(io&&(c.declared(c.p-1)||c.at('.'))){c.p=back;io=0;} // std.sys.Stdio.Name is a service of its own
 if(io)d.io|=io;
 else{
 int x,s=c.path(x);
 if(s>=0&&(c.d[s].tag==Group||c.d[s].tag==Layer)&&c.k(c.d[s].begin)=='='){
 for(int j=0;j<held;j++)if(groups[j]==s){c.fail(7,x);return;}
 if(held==MaxServices){c.fail(8,x);return;}
 groups[held++]=s;needGroup(c,d,s,x);if(c.r->error)return;}
 else{
 if(s<0||c.d[s].tag!=Service){c.fail(9,x);return;}
 unsigned bit=1u<<needed(c,d,s,x);if(c.r->error)return;
 if(named&bit){c.fail(7,x);return;}
 named|=bit;}}
 if(!c.take(',')&&!c.line(c.p))break;}
 c.expect('}');}
D void fields(Cursor&c,Decl&d){
 c.expect('(');
 int most=(d.tag==Fn||d.tag==Sig)&&!d.intrinsic?MaxParams:MaxFields;
 while(!c.take(')')&&!c.r->error){
 if(d.count==most){c.fail(8,c.p);return;}
 if(c.at('@')&&!d.intrinsic)attributes(c,d.tag==Sig?d.owner:-1);
 if(d.tag==Sig&&d.intrinsic){c.take(Dots);if(c.take('@')){if(!c.eq(c.p,"ptr"))c.fail(3,c.p);c.p++;}}
 if(c.eat(W("mut")))d.muts|=1ull<<d.count;else if(c.eat(W("move")))d.moves|=1ull<<d.count;
 int j=d.count++;d.fields[j]=c.declaredName(true);
 for(int q=0;q<j;q++)if(c.same(d.fields[q],d.fields[j])&&c.word(d.fields[j])!=W("_")){c.fail(7,d.fields[j]);return;}
 c.expect(':');c.inner=false;c.allowClosure=!(d.muts>>j&1);d.types[j]=c.type();c.allowClosure=false;if(c.inner)d.views|=1ull<<j;
 bool failing=d.types[j]>=Composite&&c.types.kind(d.types[j])==Failing;if(failing)d.forwardRow=true;
 if(d.tag==Fn&&d.flags&InlineHint&&d.types[j]>=Composite&&c.types.kind(d.types[j])==FnOf)d.flags|=CallsBack;
 if(c.take('=')){
 if(d.owner<0?d.tag!=Fn:c.d[d.owner].tag!=Trait||d.tag!=Sig){c.fail(3,c.p-1);return;}
 d.optional|=1ull<<j;d.params[j]=skipValue(c);}
 // Only a closure may follow, as the last one.
 else if(d.optional&&(!(c.at(')')||(c.at(',')&&c.k(c.p+1)==')'))||(!failing&&!c.types.isFn(d.types[j])))){c.fail(3,d.fields[j]);return;}
 if(!c.comma()){c.expect(')');break;}}}
// A std.sync.Shared or Mutex. A layer releases one it holds by itself, see releases().
D bool synced(Job&g,int ty){
 if(ty<Composite||g.types.kind(ty)!=Instance)return false;
 Decl&v=g.d[g.types.a(ty)-Named];
 return v.space==StdSyncSpace&&!v.member&&(g.eq(v.name,"Shared")||g.eq(v.name,"Mutex"));}
D __noinline__ void failures(Cursor&c,Decl&d);
// bundle G = { A, B } (also layer G = ...) or layer L(state): S, T needs { U } fails { E } { operations }
D void layerHead(Cursor&c,Decl&d){
 bool group=c.take('=');
 if(group){d.tag=Group;c.expect('{');if(c.at('}')){c.fail(3,c.p);return;}}
 else{if(c.at('('))fields(c,d);c.expect(':');}
 do{
 int x,j=c.path(x);
 // Whether j is a layer or a group is not settled yet, so the use site checks a member.
 if(j<0||(!group&&c.d[j].tag!=Service)){c.fail(9,c.p-1);return;}
 if(d.arity==MaxFields){c.fail(8,c.p-1);return;}
 if(group)for(int q=0;q<d.arity;q++)if(d.params[q]==j){c.fail(7,x);return;}
 d.params[d.arity++]=j;
 }while(!c.r->error&&(group?c.comma():c.take(','))&&!c.at('}'));
 if(group){c.expect('}');return;}
 needs(c,d);d.ret=U64;
 if(c.eat(W("fails"))){failures(c,d);d.fallible=d.fails!=0;}
 for(int j=0;j<d.count;j++)if(d.moves>>j&1&&synced(c,d.types[j]))d.cleans|=1;
 if(c.p!=d.body)c.fail(3,c.p);
 c.expect('{'); // layerState checks what is in it
 // The lets stand between the operations. resolve evaluates them when the layer is provided.
 while(c.p<d.end-1&&!c.r->error){
 if(!c.eat(W("let"))){
 int w=c.word(c.p);if(w==W("defer"))d.cleans|=1;else if(w==W("errdefer"))d.cleans|=2;else if(c.at(Range))d.rest=true;
 int m=c.t[c.p].mate;c.p=m>c.p?m+1:c.p+1;continue;}
 int j=d.count+d.slot;if(j==MaxFields){c.fail(8,c.p);return;}
 d.fields[j]=c.expect('a');for(int q=d.count;q<j;q++)if(c.same(d.fields[q],d.fields[j]))c.fail(7,d.fields[j]);
 c.expect(':');d.types[j]=c.type();if(!c.at('='))c.fail(3,c.p);
 if(synced(c,d.types[j]))d.cleans|=1;
 d.slot++;}
 c.p=d.end;}
D __forceinline__ bool owns(Job&g,int i){
 if(g.d[i].tag==Test&&!g.t[g.d[i].name].len)return true;
 for(unsigned p=Names::hash(g,g.d[i].name,g.d[i].member,g.d[i].space);;p++){
 int j=g.names.slot[p&g.names.mask];
 if(j==i)return true; // the usual case, without a look at the text
 if(j<0||g.named(j,g.d[i].name,g.d[i].member,g.d[i].space))return false;}}
// Above every item index, so items' atomicMax cannot elect an entry during a check.
constexpr int CheckPackage=0x7fffffff;
// The types of a fails row. Out of line, for its array and its registers.
D __noinline__ void failures(Cursor&c,Decl&d){
 if(d.forwardRow&&c.eat("E"))return;
 bool found=false;
 c.expect('{');int q[MaxFields],n=0;
 while(!c.r->error&&!c.take('}')){
 if(n==MaxFields){c.fail(8,c.p);return;}
 if(d.forwardRow&&c.eat("E")){if(found)c.fail(3,c.p-1);found=true;}
 else{q[n]=c.type();if(q[n]<Named)c.fail(9,c.p-1);n++;}
 if(!c.comma()&&!c.at('}'))c.fail(3,c.p);}
 if(d.forwardRow&&!found)c.fail(3,c.p);
 while(n--)d.fails=c.types.make(Cons,q[n],d.fails);}
// The enclosing item skips its braces. Check the gap up to each member head
// after all item boundaries are available, including the first and empty gaps.
D __noinline__ void memberPrefix(Cursor&c,int i,int owner){
 const Decl&o=c.d[owner];
 int first=~c.heads[i],p=o.body+1;
 if(i>owner+1){
 const Decl&prev=c.d[i-1];p=prev.end;
 if(o.tag==Trait&&!prev.body&&c.k(p)==';')p++;}
 int seen=0;
 while(p<first&&c.k(p)=='@'&&o.tag==Impl){
 int a=p++,bit=c.eq(p,"inline")?1:c.eq(p,"cold")?2:c.eq(p,"overflow")?4:
     c.eq(p,"budget")?8:c.eq(p,"todo")?16:c.eq(p,"target_feature")?32:0;
 if(!bit||(seen&bit&&bit!=4)||(bit<=2&&(seen&3))){c.fail(bit?7:3,a);return;}
 seen|=bit;p++;
 if(c.k(p)=='('&&!c.line(p))p=c.t[p].mate+1;} // see markedBefore
 if(p<first&&((c.eq(p,W("pub"))&&!c.line(p+1))||(o.tag==Trait&&c.eq(p,W("priv")))))p++;
 if(p!=first)c.fail(3,p);}
// Whether the receiver of d can be a number: its own type, that of a blanket impl, or Self in a default.
D __noinline__ bool takesNumber(Job&g,Decl&d){
 int ty=d.types[0];if(ty==SelfType)return d.standard();
 if(ty>=Named&&ty<Open)return g.d[ty-Named].tag==Refined;
 return ty<Named;} // the type parameters are among these
// The names of a struct or enum with more than MaxFields members are found through a hash table of as many
// places behind the names in fields. A line break may part two members, so there is one token for each at least.
D __noinline__ void indexMembers(Job&g,Decl&d){
 int n=d.count;
 for(int q=0;q<n;q++)d.fields[n+q]=-1;
 for(int j=0;j<n;j++){
 int q=Names::hash(g,d.fields[j])%unsigned(n);
 for(;d.fields[n+q]>=0;q=q+1<n?q+1:0)if(g.same(d.fields[d.fields[n+q]],d.fields[j])){g.fail(7,d.fields[j]);return;}
 d.fields[n+q]=j;}}
// Type attributes other than the built-ins name declarations. Resolve
// them after indexing so a later declaration in the same file is visible.
D __noinline__ void nominalAttributes(Cursor&c,int own){
 int end=c.p,first=c.heads[own];
 for(int j=first-1;j>=c.from&&!c.r->error;){
 if(c.eq(j,W("pub"))||c.eq(j,W("priv"))||c.eq(j,W("linear"))){j--;continue;}
 int name=(c.k(j)==')'?c.t[j].mate:j+1)-1;
 if(name<=c.from||c.k(name)!='a')break;
 int at=name-1;
 while(at>=c.from+2&&c.k(at)=='.')at-=2;
 // A previous function can end with = @intrinsic(...) without a semicolon.
 if(c.k(at)!='@'||(at>c.from&&c.k(at-1)=='='))break;
 if(at!=name-1||!(c.eq(name,W("derive"))||c.eq(name,"prelude")||c.eq(name,"repr")||
                  c.eq(name,"align")||(c.keeps()&&(c.eq(name,"interior_mut")||c.eq(name,"lang"))))){
 c.p=at+1;int x;
 if(c.path(x)<0)c.fail(10,at+1);
 c.p=at;attributes(c,own,true);}
 else if(!c.keeps()&&!c.eq(name,W("derive"))&&c.k(name+1)=='('&&!c.line(name+1)){c.p=name+1;attributeArguments(c);}
 j=at-1;}
 c.p=end;}
// Whether the token p is decimal digits that fit in u64, which n then holds.
D __noinline__ bool decimalArgument(Cursor&c,int p,U&n){
 const char*q=c.s+c.t[p].pos;n=0;bool good=c.k(p)=='0';
 for(int j=0;good&&j<c.t[p].len;j++)if(q[j]!='_'){
 U digit=U(q[j]-'0');good=digit<10&&n<=(~0ull-digit)/10;n=n*10+digit;}
 return good;}
// The arguments of @budget from p to end: limits, each once, and whether they hold at run time.
D __forceinline__ void budgetArguments(Cursor&c,int p,int end){
 int seen=0;bool counts=false;
 while(p<end){
 int key=p,bit=c.eq(p,"max_heap_allocs")?1:c.eq(p,"max_steps")?2:c.eq(p,"max_buffer_copies")?4:c.eq(p,"runtime")?8:0;
 if(!bit||c.k(p+1)!=':'){c.fail(3,key);return;}
 if(seen&bit){c.fail(7,key);return;}
 seen|=bit;p+=2;
 int deep=0;while(c.k(p)=='('){p++;deep++;}
 bool good=true;
 if(bit==8){counts=c.eq(p,W("true"));good=counts||c.eq(p,W("false"));}
 else{U n;good=decimalArgument(c,p,n);}
 if(!good){c.fail(3,p);return;}
 p+=1+deep;if(c.k(p)==',')p++;}
 if(!(seen&7)||(counts&&!(seen&1)))c.fail(3,end);}
// What only a test or a prop has before it, as bits of markedBefore().
enum{Seeded=8,Trials=16,Skips=32,Timed=64,Tagged=128};
// The arguments of one of these from p to end: one number, for @timeout behind its unit, one text that says something, or the
// words of a @tag. attributeArguments() has read them, so a text here has no holes.
D __noinline__ void testArguments(Cursor&c,int bit,int p,int end){
 int x=p,count=0;bool good=true;
 for(;good&&p<end;count++){
 U most=bit==Trials?1000000:~0ull;
 if(bit==Timed){
 if(c.eq(p,"secs"))most/=1000;else good=c.eq(p,"ms");
 good=good&&c.k(p+1)==':';p+=2;}
 int deep=0;while(c.k(p)=='('){p++;deep++;}
 if(bit&(Skips|Tagged)){
 good=good&&c.k(p)=='"'&&c.k(p+1)==Text;
 if(!good)break;
 const char*q=c.s+c.t[p+1].pos;bool says=false,word=true;
 for(int j=0;j<c.t[p+1].len;j++){
 says|=q[j]>' '||q[j]<0;word&=(q[j]>='a'&&q[j]<='z')||(q[j]>='0'&&q[j]<='9')||q[j]=='_'||q[j]=='-';}
 good=bit==Skips?says:says&&word;p+=3;}
 else{U n;good=good&&decimalArgument(c,p,n)&&n<=most&&(n||bit==Seeded);p++;}
 p+=deep;if(c.k(p)==',')p++;}
 if(!good||!count||(count>1&&bit!=Tagged))c.fail(3,min(x,end));}
// Whether the attribute x may stand before a declaration of this kind.
D __forceinline__ bool allowedBefore(Cursor&c,int tag,int x,bool prop){
 switch(tag){
 case Fn:return c.eq(x,"inline")||c.eq(x,"cold")||c.eq(x,"overflow")||c.eq(x,"budget")||c.eq(x,"export")||
                c.eq(x,"c_fn")||c.eq(x,"target")||c.eq(x,"interpolator")||c.eq(x,"todo");
 case Const:return c.eq(x,"budget")||c.eq(x,"export");
 case Test:return c.eq(x,"skip")||c.eq(x,"timeout")||c.eq(x,"tag")||c.eq(x,"target")||(prop&&(c.eq(x,"seed")||c.eq(x,"trials")));
 case Trait:return c.eq(x,"deriver")||c.eq(x,"attrs")||c.eq(x,"uses");}
 return false;}
// The attributes before a declaration other than a struct or an enum, whose keyword is at j. Those of a service
// and its operations name declarations, like those of a struct. An extern service has more of its own.
D __noinline__ void markedBefore(Cursor&c,const Decl&d,int j){
 const bool prop=c.word(j)==W("prop");
 while(c.eq(j-1,W("pub"))||c.eq(j-1,W("priv"))||c.eq(j-1,W("linear"))||c.eq(j-1,"extern")||c.eq(j-1,"shareable"))j--;
 int back=c.p,seen=0;c.p=attributesFrom(c,j);
 bool serves=d.tag==Service||d.tag==Sig,foreign=serves&&(d.tag==Sig?isExtern(c,d.owner):externAt(c,c.heads[&d-c.d]-1));
 while(c.p<j&&!c.r->error){
 // A function before this one can end with = @intrinsic(...).
 bool value=c.p>c.from&&c.k(c.p-1)=='=';
 const int at=c.p++,x=c.expect('a');while(c.take('.'))c.expect('a');
 bool single=c.p==x+1;
 int open=c.at('(')&&!c.line(c.p)?c.p:0;
 if(value){if(open)c.skip();continue;}
 // modifiers() has read the list of a @derive. A function or service takes only traits that run a @deriver.
 if(single&&c.word(x)==W("derive")&&(d.tag==Fn||d.tag==Service)&&d.owner<0){
 if(d.flags&(Copied|DeriveEq|DeriveOrd|DeriveShow|DeriveHash|DeriveBits))c.fail(5,x);
 if(open)c.skip();else c.fail(3,x);
 continue;}
 if(serves&&!foreign){
 int last;c.p=x;
 if(c.path(last)<0&&c.names.library())c.fail(10,x);
 if(c.r->error)break;
 c.p=at;attributes(c,d.tag==Sig?d.owner:int(&d-c.d),true);continue;}
 if(!foreign&&!(single&&allowedBefore(c,d.tag,x,prop))){c.fail(10,x);break;}
 // @target(os = "..") is an older form, see targetSystems().
 if(open){if(c.k(open+2)=='=')c.skip();else if(d.tag==Trait)deriverArguments(c);else attributeArguments(c,d.tag==Test&&c.eq(x,"tag"));}
 if(c.r->error||foreign)continue;
 int bit=c.eq(x,"inline")?1:c.eq(x,"cold")?2:c.eq(x,"budget")?4:c.eq(x,"seed")?Seeded:c.eq(x,"trials")?Trials:
         c.eq(x,"skip")?Skips:c.eq(x,"timeout")?Timed:c.eq(x,"tag")?Tagged:0;
 if((seen&bit&~Tagged)||(bit&3&&seen&3)){c.fail(7,x);break;}
 seen|=bit;
 if(!bit)continue;
 int lo=open+1,hi=open?c.t[open].mate:lo;
 if(hi>lo&&c.k(hi-1)==',')hi--;
 if(bit==4){budgetArguments(c,lo,hi);continue;}
 if(bit>4){testArguments(c,bit,lo,hi);continue;}
 while(lo<hi&&c.k(lo)=='('&&c.t[lo].mate==hi-1){lo++;hi--;}
 if(hi>lo&&(bit==2||hi!=lo+1||!(c.eq(lo,"always")||c.eq(lo,"never"))))c.fail(3,lo);}
 c.p=back;}
// Reads the signature of a function with nothing but parameters and a result of scalar types, which most
// functions are. True when that was all of it. Otherwise nothing it wrote counts, and signature() reads it
// from the start, which also reports every error.
D __forceinline__ bool plainSignature(Job&g,Decl&d,int i){
 constexpr int Extra=Attributed|Copied|DeriveEq|DeriveOrd|DeriveShow|DeriveHash|DeriveBits|DeriveOther;
 if(d.tag!=Fn||d.owner>=0||d.member||d.generics||d.intrinsic||d.flags&Extra||g.r->entry<0||i==g.r->entry)return false;
 const int end=d.rules?d.rules:d.body;
 if(g.k(end-1)=='}')return false; // a needs or fails row
 auto scalar=[&](int p){Token a=g.t[p];return a.k!='a'||g.k(p+1)==Arrow?0:a.len<=3?scalarName(g.s+a.pos,a.len):g.eq(p,W("bool"))?(int)Bool:0;};
 int p=d.begin,n=0;
 if(g.k(p++)!='(')return false;
 while(g.k(p)!=')'){
 // mut, move and _ are words too.
 if(n==MaxFields||g.k(p)!='a'||g.word(p)||g.k(p+1)!=':')return false;
 for(int q=0;q<n;q++)if(g.same(d.fields[q],p))return false;
 int ty=scalar(p+2);if(!ty)return false;
 d.fields[n]=p;d.types[n++]=ty;p+=3;
 if(g.k(p)==',')p++;else if(g.k(p)!=')')return false;}
 int ret=Unit;
 if(g.k(++p)==Arrow){if(!(ret=scalar(p+1)))return false;p+=2;}
 if(p!=end||g.eq(d.name,"main")||!owns(g,i))return false;
 d.count=n;d.ret=ret;d.arity=0;return true;}
D __noinline__ void signature(Job&g,int i){
 TASK;
 // Before parse, reserve two reverse-list heads per generic parameter
 // (layouts, then typeIds) in the unused IR. Even malformed items may be named by another worker.
 if(d.tag==Fn&&d.generics&&!d.intrinsic&&(d.owner<0||g.d[d.owner].tag==Impl)){
 if(g.f[i].ops<2*d.generics){g.fail(8,d.name);return;}
 d.labels[0]=0;g.f[i].ir[0].op=0;g.f[i].ir[0].a=0;for(int z=0;z<2*d.generics;z++)g.f[i].ir[z].val=0;}
 else if(d.tag==Impl&&d.generics)d.labels[0]=0;
 if(d.tag==Fn&&d.owner<0&&!d.member&&d.space==d.inside&&i!=g.r->entry&&g.r->entry!=CheckPackage&&g.eq(d.name,"main")){g.fail(6,d.name);return;}
 if(g.base&&i==g.base&&g.r->entry<0)g.fail(6,g.from);
 if(d.tag!=Impl&&(d.owner<0?owns(g,i):operation(g,d.owner,d.name)==i)==false){g.fail(7,d.name);return;}
 Cursor c{g,d.begin,&d};d.arity=0;c.enter(i);
 if(d.flags&(Copied|DeriveEq|DeriveOrd|DeriveShow|DeriveHash|DeriveBits|DeriveOther))ownDerives(c,d);
 if(d.owner>=0&&(g.d[d.owner].tag==Impl||g.d[d.owner].tag==Trait)){
 memberPrefix(c,i,d.owner);if(g.r->error)return;}
 if(!g.keeps()&&(d.owner>=0||d.flags&Attributed)&&d.tag!=Struct&&d.tag!=Enum){
 int j=g.heads[i];markedBefore(c,d,j<0?~j:j);if(g.r->error)return;}
 if((d.tag==Impl||d.tag==Trait)&&!d.ops&&d.body+1!=d.end-1){g.fail(3,d.body+1);return;}
 implement(c,d,i);if(d.tag==Impl||g.r->error)return;
 // One slot in a trait operation's substitution vector is reserved for Self.
 if(d.tag==Trait){
 if(d.generics>=MaxFields)g.fail(8,d.name);
 // Only read for its errors: what a trait asks of its parameters is not kept.
 else if(d.generics){bounds(c,d);d.bounds=0;d.copied=0;}
 return;}
 if(d.generics&&d.owner<0){
 if(i==g.r->entry){g.fail(6,d.name);return;}
 for(int q=d.generic;q;q=c.nextGeneric(q))for(int z=d.generic;z!=q;z=c.nextGeneric(z))if(g.same(q,z)){g.fail(7,q);return;}
 bounds(c,d);c.generics();
 if(d.tag==Fn&&!d.intrinsic&&!g.r->error){unsigned m=layoutMask(c,d);d.directLayouts=m;d.directTypeIds=m>>16;}}
 else if(d.generics&&d.owner>=0&&g.d[d.owner].tag==Impl&&d.tag==Fn&&!d.intrinsic&&!g.r->error){
 unsigned m=layoutMask(c,d);d.directLayouts=m;d.directTypeIds=m>>16;}
 if(d.tag==Struct||d.tag==Enum){
 nominalAttributes(c,i);
 c.expect('{');
 while(!c.take('}')&&!g.r->error){
 if(d.count==MaxMembers){g.fail(8,c.p);return;}
 if(c.at('@')){d.fieldAttributes=true;attributes(c,i);}
 if(g.k(c.p+1)=='a'&&!c.eat(W("pub"))&&c.eat(W("priv")))d.privs|=1ull<<min(d.count,63);
 int j=d.count++;d.fields[j]=c.declaredName();
 if(j<64)for(int q=0;q<j;q++)if(g.same(d.fields[q],d.fields[j])){g.fail(7,d.fields[j]);return;}
 if(d.tag==Struct){
 d.params[j]=0;c.expect(':');c.inner=false;d.types[j]=c.type();if(c.inner)d.views|=1ull<<min(j,60);
 if(c.take('=')){d.fieldDefaults=true;d.labels[j]=0;d.params[j]=skipValue(c);}}
 else{
 d.types[j]=d.arity;
 int end=c.take('(')?')':c.take('{')?'}':0;
 if(end&&!(end=='}'&&c.at(end)))do{
 if(d.arity-d.types[j]==MaxPayload){g.fail(8,c.p);return;}
 d.labels[d.arity]=0;if(c.at('@')){d.fieldAttributes=true;attributes(c,i);}
 // One private field makes the variant private.
 if(end=='}'&&g.k(c.p+1)=='a'&&!c.eat(W("pub"))&&c.eat(W("priv")))d.privs|=1ull<<min(j,63);
 if(end=='}'||(c.at('a')&&g.k(c.p+1)==':')){
 int x=d.labels[d.arity]=c.declaredName();c.expect(':');
 for(int q=d.types[j];q<d.arity;q++)if(d.labels[q]&&g.same(d.labels[q],x)){g.fail(7,x);return;}}
 c.inner=false;d.params[d.arity]=c.type();if(c.inner)d.views|=1ull<<min(d.arity,60);
 if(end=='}'&&c.take('=')){d.optional=1;skipValue(c);}
 d.arity++;
 }while(!g.r->error&&c.comma()&&!c.at(end));
 if(end)c.expect(end);}
 if(!c.comma()&&!c.at('}'))g.fail(3,c.p);}
 if(d.tag==Enum&&d.optional)for(int j=0;j<d.arity;j++)d.types[d.count+j]=0;
 if(d.count>MaxFields&&!g.r->error)indexMembers(g,d);
 return;}
 if(d.tag==Test){
 d.ret=Unit;if(c.at('('))fields(c,d);if(c.p!=d.body)g.fail(3,c.p);
 // Resolve and check ownership like any unit-returning function. TestName keeps
 // these declarations private to the test runner, including parameterized tests.
 if(g.r->entry==CheckPackage)d.tag=Fn;
 return;}
 if(d.tag==Refined){
 c.expect('=');d.types[0]=c.type();d.count=1;d.ret=Bool;if(!c.eat(W("where"))||c.p!=d.body)g.fail(3,c.p);
 return;}
 if(d.tag==Const){
 c.expect(':');d.ret=c.type();c.expect('=');if(c.p!=d.body)g.fail(3,c.p);
 return;}
 if(d.tag==Layer){layerHead(c,d);if(c.p!=d.end)g.fail(3,c.p);return;}
 if(d.tag==Service){
 if(g.eq(c.p,"default")){int x;c.p++;d.params[0]=c.path(x);d.arity=1;if(d.params[0]<0)g.fail(9,x);}
 c.expect('{');if(d.ops)marks(c);if(d.ops?!g.eq(c.p,W("fn")):!c.at('}'))g.fail(3,c.p);return;}
 fields(c,d);
 c.view=c.inner=false;d.ret=c.take(Arrow)?c.type():Unit;d.views|=U(c.view)<<ViewResult|U(c.inner)<<ViewNamed;
 if(g.eq(c.p,W("from"))){c.p++;c.skip();}
 needs(c,d);
 if(c.eat(W("fails"))){failures(c,d);if(g.r->error)return;}
 if(d.forwardRow)d.fails=c.made(Cons,RowE,d.fails);
 d.fallible=d.fails!=0;
 if(d.muts&1&&(d.owner>=0||d.member)&&takesNumber(g,d))atomicOr(&g.r->shared->writers,g.mark(d.name));
 if(d.tag==Sig&&g.d[d.owner].tag==Service){
 if(g.base&&d.intrinsic)externTarget(g,d);
 if(isExtern(g,d.owner)!=(d.intrinsic!=0))g.fail(3,c.p);
 if(d.intrinsic){if(d.intrinsic!=d.name)c.expect('=');c.p=d.end;}}
 if(d.tag==Fn){if(c.p!=(d.rules?d.rules:d.body))g.fail(3,c.p);c.p=d.end;}
 if(d.standard()){if(c.p!=d.body||d.needs||d.io)g.fail(3,c.p);c.p=d.end;}
 if(c.p!=d.end)g.fail(3,c.p);
 if(i==g.r->entry){
 if(d.count||(d.ret!=Unit&&d.ret!=Byte))g.fail(6,d.name);
 d.slot=d.needs;d.needs=0;}}
// Here g is only read, so a function with a plain signature needs no copy of it on the stack.
KERNEL void signatures(Job g){
 INDEX+g.base;if(i>=g.r->nf)return;
 if(!g.keeps()&&!g.halted()&&plainSignature(g,g.d[i],i))return;
 Job own=g;signature(own,i);}
#include "parse.cuh"
