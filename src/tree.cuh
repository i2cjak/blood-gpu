#pragma once
#include "symbols.cuh"
#include "types.cuh"
#include "numeric.cuh"
constexpr int MaxNeeds=8,MaxOps=64;
// Sig is a service operation. A Layer compiles to its constructor. Group is a named set of layers.
// A Refined type, `type N = T where rule`, compiles to the function self -> bool of its rule.
// ret is Bool and types[0] is T.
// A Const compiles to a function without parameters whose root is an expression.
// A Test is resolved like a function without parameters, but it leaves no code in a build.
enum {Fn,Struct,Enum,Service,Layer,Sig,Group,Trait,Impl,Test,Const,Refined}; // Trait and Impl: traits.cuh
// Everywhere: marked @prelude, so found without its namespace. LikeC: @repr(C), and not a union.
// Bare: @repr(transparent).
enum {Pub=1,Priv=2,Linear=4,Copied=8,DeriveEq=16,DeriveOrd=32,DeriveShow=64,Everywhere=128,InlineHint=256,LikeC=512,Bare=1024,Wraps=2048}; // Decl.flags
// Match the same dotted namespace state as Names::extend. Keep this constant
// so recognition never needs to rescan a namespace.
constexpr U spaceOf(const char*name){
 U h=14695981039346656037ull;
 while(*name)h=(h^(unsigned char)*name++)*1099511628211ull;
 return h;
}
constexpr U StdSpace=spaceOf("std"),StdSyncSpace=spaceOf("std.sync"),StdMemSpace=spaceOf("std.mem");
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
 unsigned privs;    // bit i: struct field i is priv
 unsigned views;    // bit i: field or parameter i is a view. Bit 31: the result
 int fails,services; // type lists (Cons): error types of the fails row, services of the needs row
 unsigned muts,moves; // bit i: parameter i is declared mut or move
 U failure;         // of an item of the kept part: byte<<32|code of its error, or 0. Set for no other
 unsigned copied;     // bit i: type parameter i is bound by Copy, see bounds
 bool forwardRow; // a callback parameter binds the open failure row E
 bool fallible; // returns an error word. An operation follows its service, whatever its own row
 // An operation of an extern service is a function too, see lower_extern.cuh. So is one with a
 // default body, which layers without their own version use.
 D bool standard()const{return tag==Sig&&body&&!intrinsic;}
 D bool code()const{return (tag==Fn&&!intrinsic)||tag==Layer||tag==Const||tag==Refined||(tag==Sig&&(intrinsic||body));}
};
// Entries past count, arity, needs or bounds are undefined.
struct Decl:Head{
 int fields[MaxFields],types[MaxFields];
 // For structs, params[i] is the token of field i's default value, or 0.
 // For enums, types[i] begins variant i's payload in params; arity is
 // the total number of payload words across variants.
 // A layer lists the services it provides here, a group its member layers, and a service its
 // default layer.
 int params[MaxFields];
 int labels[MaxFields]; // enum payload word i: its field name, or 0
 int need[MaxNeeds];
 int bound[MaxNeeds]; // trait bounds, see boundType. An impl passes its own to its operations
 D int width(int i)const{return (i+1<count?types[i+1]:arity)-types[i];}
 // Arguments, one dictionary per bound, one provider per needed service, then an operation's
 // own provider record or dictionary.
 D int inputs()const{return count+bounds+needs+(owner>=0);}
};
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
 PatBind,PatWild,PatLit, // pos=token, PatLit a=Literal
 PatVariant,// pos=name, a=pattern list, b=qualifier token or -1,
            // c: bit 0 with .., bit 1 written with braces, so a=PatField list
 PatTuple,PatOr, // a=pattern list
 PatStruct, // pos=type name, a=PatField list, c=1 with ..
 PatField,  // pos=field, a=pattern or 0
 LetPat,    // a=pattern, b=value, c=else block
 ForIn,     // a=pattern, b=iterable (maybe Mut or Move), c=body
 ForElse,   // a=For or ForIn, b=else block, run when nothing broke out. Break carries a value
 Upto,      // a=inclusive end of a range or slice. Its value is a+1
 Span,      // a..b as a value, c=1 when b is included
 Typed,     // a=value, b=its declared type
 Assert,    // a=condition, or 0 to fail always
 Repeat,    // [a; b], b=number token
 TypeName,  // pos=name, a=type. Stands before .Variant or .function
 CallOf,    // a=callee value, b=argument list. Call has a plain name or a method
 Using};    // an entry of Provide. pos=layer, a=arguments, b=service token of S = L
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
struct Op{int op,a;U val;};
struct Local{int name,ty,weight,reg,ref;};
// Arrays live in the shared arena. nodes, ops and names are their capacities.
struct Function{
 int nn,root,no,nl,len,start,nodes,ops,names;
 int owns; // set by resolve when own has something to check
 int mark;           // see region.cuh
 Node*tree;Local*locals;Op*ir;int*pc,*scope;
};
struct Job:Source{Decl*d;Function*f;unsigned char*out;int room;Names names;Types types;
 // Out of line: inlined at every call site it makes resolve and parse slower. It takes values,
 // because a call with the address of a Job keeps the whole Job on the stack.
 D __noinline__ static void failAt(Report*r,Token*t,int n,int code,int i){r->reduce(code,t[i].k?t[i].pos:n);}
 D void fail(int code,int i){failAt(r,t,n,code,i);}
 D bool keeps()const{return !base;} // this is the kept part, not a request
 // True when a newline separates token j from the one before it.
 D bool line(int j){
 if(!k(j))return true;
 for(int z=t[j-1].pos+t[j-1].len;z<t[j].pos;z++)if(s[z]=='\n')return true;
 return false;}
 U home=0;int file=0; // namespace and file of the declaration this worker is reading
 // Out of line: inlined into Lower::visit, a lookup loop slows resolve tenfold.
 D __noinline__ int entry(int name,int member,U space){
 for(int level=0;level<names.levels();level++)for(unsigned p=Names::hash(*this,name,member,space);;p++){
 int j=names.at(level,p);if(j<0)break;
 if(named(j,name,member,space))return visible(j)?j:-1;}
 return -1;}
 D bool upper(int x){char c=s[t[x].pos];return c>='A'&&c<='Z';}
 // A bare name belongs to the current namespace, or else to the root, or else to the prelude of std.
 D int find(int name,int member=0){
 if(!k(name))return -1;
 int j=entry(name,member,home);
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
 // priv: the same namespace. A priv method: the same file.
 D bool visible(int j){return !(d[j].flags&Priv)||(d[j].inside==home&&(!d[j].member||d[j].file==file));}
 D int fileOf(int byte){int a=0,b=nfiles;while(b-a>1){int m=(a+b)/2;if(files[m]<=byte)a=m;else b=m;}return a;}
};
// A dotted prefix, read below the current namespace and from the root.
struct Path{
 U below=0,root=0;
 D void add(Job&g,int name){
 if(root){below=below?Names::extend(g,below,name):0;root=Names::extend(g,root,name);}
 else{below=g.home?Names::extend(g,g.home,name):0;root=Names::extend(g,0,name);}}
 D int find(Job&g,int name,int member=0){
 if(!root)return g.find(name,member);
 int j=below?g.entry(name,member,below):-1;
 return j<0?g.entry(name,member,root):j;}
};
struct Cursor:Job{
 int p;Head*owner=nullptr;int nest=0;
 U top=stackAt(); // where this worker started
 int spaces=0; // see Decl::spaces
 int self=0;   // what Self means here, or 0
 // The declaration a dotted name refers to. x is its last token.
 D int path(int&x){
 Path q,above;int last=0;while(at('a')&&k(p+1)=='.'&&k(p+2)=='a'){above=q;last=p;q.add(*this,p);p+=2;}
 x=expect('a');if(r->error)return -1;
 return last&&upper(last)?above.find(*this,last,x):q.find(*this,x);}
 D bool at(int c){return k(p)==c;}
 D bool take(int c){if(!at(c))return false;p++;return true;}
 D bool eat(int w){if(word(p)!=w)return false;p++;return true;}
 D bool eat(const char*w){if(!eq(p,w))return false;p++;return true;}
 // A newline can replace a comma.
 D bool comma(){return take(',')||line(p);}
 D int expect(int c){int x=p;if(!take(c))fail(3,p);return x;}
 D void skip(){if(!k(p)||t[p].mate<=p){fail(2,p);return;}p=t[p].mate+1;}
 D bool sys(const char*w){
 if(eq(p,W("std"))&&k(p+1)=='.'&&eq(p+2,"sys")&&k(p+3)=='.'&&eq(p+4,w)){p+=5;return true;}return false;}
 bool view=false; // the last type() had view in front
 // Finds type parameter names without copying them. q is one name, the result the next, or 0.
 D int nextGeneric(int q){
 for(int angle=0;k(q);q++){
 int c=k(q);
 if(c=='<')angle++;
 else if(c=='>'){if(!angle)return 0;angle--;}
 else if(c==','&&!angle)return k(q+1)=='>'?0:q+1;}
 return 0;}
 D int generics(){ // at <. Leaves p after >
 int n=0,q=p+1;
 for(int z=q;z&&n<=MaxFields&&!r->error;z=nextGeneric(z)){if(k(z)!='a')fail(3,z);n++;}
 for(int angle=0;k(p);p++){if(at('<'))angle++;else if(at('>')&&!--angle){p++;break;}}
 if(n>MaxFields)fail(8,q);
 owner->generic=q;return n;}
 D int types_(int end,bool modes){ // comma list up to end, as a type list
 int q[MaxFields],kinds[MaxFields],n=0,l=0;
 while(!r->error&&!take(end)){
 if(n==MaxFields){fail(8,p);return 0;}
 kinds[n]=modes&&eat(W("mut"))?ConsMut:modes&&eat(W("move"))?ConsMove:Cons;q[n++]=type();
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
 if(++nest>40||stackLow(top)){fail(8,p);return 0;}
 bool borrowed=false,closed=false;int ty=0,x=p;
 while(eq(p,W("view"))&&!line(p+1)&&(k(p+1)=='a'||k(p+1)=='('||k(p+1)=='[')){p++;borrowed=true;}
 if(take('(')){
 int l=types_(')',true);
 if(at(Arrow)){p++;ty=arrow(l);closed=true;}
 else if(!l)ty=Unit;
 else{
 for(int q=l;q;q=types.b(q))if(types.kind(q)!=Cons)fail(3,x);
 ty=types.b(l)||k(p-2)==','?made(TupleOf,l):types.a(l);}}
 else if(take('[')){
 int e=type();
 if(take(';')){
 int y=expect('0'),len=0;if(!k(y))return 0;
 for(int j=0;j<t[y].len;j++){char z=s[t[y].pos+j];if(z=='_')continue;if(z<'0'||z>'9'||len>50000000){fail(4,y);return 0;}len=len*10+z-'0';}
 if(!len)fail(4,y);ty=made(ArrayOf,e,len);
 }else ty=made(SliceOf,e);
 expect(']');}
 else if(at('|')||at(Or)){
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
 else if(eq(p,W("fn"))&&k(p+1)=='('){p+=2;int l=types_(')',true);ty=made(FnOf,l,take(Arrow)?type():Unit);closed=true;}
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
 if(!closed&&!r->error&&take(Arrow))ty=arrow(ty==Unit?0:made(Cons,ty));
 view=borrowed;return ty;}
};
D int operation(Job&g,int owner,int name);
#include "traits.cuh"
// Everything between two declarations: namespaces, tests and visibility.
D void between(Cursor&c,int stop){
 while(c.p<stop&&!c.r->error){
 if(c.eat(W("namespace"))){c.spaces=c.expect('a');while(c.take('.'))c.expect('a');
 if(!c.take(';')&&c.p<c.r->nt&&!c.line(c.p))c.fail(3,c.p);continue;}
 if(c.take('@')){c.expect('a');while(c.take('.'))c.expect('a');if(c.at('(')&&!c.line(c.p))c.skip();continue;}
 if(c.p<stop&&stop<c.r->nt&&c.p>=stop-3&&!c.line(c.p+1)&&(c.eat(W("pub"))||c.eat(W("priv"))||c.eat(W("linear"))||(c.k(stop)&&c.eq(stop,W("service"))&&(c.eq(c.p,"shareable")||c.eq(c.p,"extern"))&&++c.p)))continue;
 c.fail(5,c.p);return;}
 if(c.p!=stop)c.fail(5,stop);}
// Attributes and visibility before an operation.
D void marks(Cursor&c){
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
D bool isExtern(Job&g,int service){
 int j=g.heads[service]-1;return g.eq(j,"extern")||(g.eq(j,"shareable")&&g.eq(j-1,"extern"));}
// Reads visibility, linear and attributes backwards from a declaration keyword.
D int modifiers(Job&g,int j){
 int flags=0;
 for(j--;j>=0;){
 int bit=g.eq(j,W("pub"))?Pub:g.eq(j,W("priv"))?Priv:g.eq(j,W("linear"))?Linear:0;
 if(bit){flags|=bit;j--;continue;}
 if(g.k(j)=='a'&&(g.eq(j,"extern")||g.eq(j,"shareable"))){j--;continue;}
 int m=g.k(j)==')'?g.t[j].mate:j+1;
 if(m<2||g.k(m-1)!='a')break;
 int at=m-2;while(at>1&&g.k(at)=='.')at-=2;
 if(g.k(at)!='@')break;
 if(g.eq(m-1,W("derive")))for(int q=m+1;q<j;q++)
 flags|=g.eq(q,"Copy")?Copied:g.eq(q,"Eq")?DeriveEq:g.eq(q,"Ord")?DeriveOrd:g.eq(q,"Show")?DeriveShow:0;
 if(at==m-2&&g.eq(m-1,"prelude"))flags|=Everywhere;
 if(at==m-2&&g.eq(m-1,"repr")){
 bool joined=false;for(int q=m+1;q<j;q++)joined|=g.eq(q,"union");
 flags|=g.eq(m+1,"transparent")?Bare:g.eq(m+1,"C")&&!joined?LikeC:0;}
 if(at==m-2&&g.eq(m-1,"inline"))flags|=InlineHint;
 if(at==m-2&&g.eq(m-1,"overflow")&&g.eq(m+1,"wrap"))flags|=Wraps;
 j=at-1;}
 return flags;}
#define WORK INDEX+g.base;TASK
#define TASK Report localReport;if(i>=g.r->nf||!g.worker(localReport))return;Decl&d=g.d[i];if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}((void)0)
// Behind the first part of a dotted name. The part before the last is a type when it starts with a
// capital, as in Vec.push and std.Vec.push. assign turns the parts before that into a namespace.
D __noinline__ void declaredPath(Cursor&c,Head&d){
 int last=d.name,before=0;
 while(c.take('.')){before=last;last=c.expect('a');if(c.r->error)return;}
 if(c.upper(before)){d.name=before;d.member=last;}else d.name=last;}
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
 case W("test"):d.tag=Test;break;case W("const"):d.tag=Const;break;case W("type"):d.tag=Refined;break;
 default:d.tag=Layer;}
 c.p=first+1;
 d.flags=nested?0:modifiers(g,first);c.owner=&d;
 if(nested){
 int j=i-1;while(j>=g.base&&g.heads[j]<0&&i-j<=MaxOps)j--;
 if(j<g.base||g.heads[j]<0){g.fail(8,first);return;}
 int head=g.heads[j];
 bool impl=g.eq(head,W("impl"));
 if(g.eq(head,W("service"))||g.eq(head,W("trait")))d.tag=Sig;else if(!impl&&!g.eq(head,W("layer"))){g.fail(5,first);return;}
 if(impl&&g.k(head+1)=='<'){int back=c.p;c.p=head+1;d.generics=c.generics();c.p=back;}
 d.owner=j;d.slot=i-j-1;}
 if(d.tag==Test){
 d.name=first;c.expect('"');while(c.p<stop&&!c.at('"'))c.p++;
 c.expect('"');if(!c.at('{'))c.fail(3,c.p);
 }else d.name=d.tag==Impl?first:c.expect('a');
 bool dotted=!nested&&c.at('.');
 if(dotted){Cursor q=c;q.owner=nullptr;Head e=d;declaredPath(q,e);c.p=q.p;d.name=e.name;d.member=e.member;} // a copy, so that c can stay in registers
 d.begin=c.p;if(d.tag!=Service&&d.tag!=Layer&&c.at('<')){if(nested)g.fail(5,c.p);d.generics=c.generics();}
 if(d.tag==Const||d.tag==Refined){
 int self=0; // the first one, in the rule of a refined type
 // The value runs to the next item or its attributes. The parser checks that it ends there.
 int from=d.tag==Const?0:W("where");
 while(c.p<stop&&(from?g.word(c.p)!=from:!c.at('=')))c.p++;
 d.body=++c.p;
 while(c.p<stop){
 int w=g.word(c.p),open=g.k(c.p);
 if(c.p>d.body&&(open==';'||((open=='@'||w==W("pub")||w==W("priv")||w==W("linear")||w==W("namespace"))&&c.line(c.p))))break;
 if((open=='('||open=='['||open=='{')&&g.t[c.p].mate>c.p)c.p=g.t[c.p].mate;
 if(from&&!self&&g.eq(c.p,"self"))self=c.p;
 c.p++;}
 if(from&&!self)g.fail(4,d.name);
 g.d[i].fields[0]=self;
 if(c.p==d.body){g.fail(3,c.p);return;}
 d.end=c.p;if(!c.take(';')&&c.p<g.r->nt&&!c.line(c.p))g.fail(3,c.p); // the next item needs a line of its own
 }else while(c.p<stop&&!g.r->error){
 Token at=g.t[c.p]; // one load for every test below
 if(at.k=='{')break;
 int word=at.k=='a'&&at.mate<-1?-1-at.mate:0;
 if(!word&&at.k!='='&&at.k!='}'&&at.k!=';'){c.p++;continue;}
 if(word==W("requires")||word==W("ensures")){
 if(!d.rules)d.rules=c.p;
 c.p++;if(word==W("ensures")&&c.at('{'))c.skip();
 continue;}
 if(!d.rules&&(word==W("needs")||word==W("fails")||word==W("from"))){c.p++;if(c.at('{'))c.skip();continue;}
 if(d.tag==Fn&&!nested&&at.k=='='&&g.k(c.p+1)=='@'&&g.eq(c.p+2,W("intrinsic"))&&g.k(c.p+3)=='('&&g.k(c.p+5)==Text){
 d.intrinsic=c.p+5;d.body=c.p;c.p+=3;c.skip();d.end=c.p;c.take(';');break;}
 if(d.tag==Sig&&(at.k=='}'||at.k==';'))break;
 if(d.tag==Sig&&at.k=='='&&g.k(c.p+1)=='"'&&g.k(c.p+2)==Text){d.intrinsic=c.p+2;c.p+=4;break;}
 c.p++;}
 if(d.tag==Sig){
 // Bound by an attribute instead of a symbol. No call of it is possible yet.
 if(!d.intrinsic&&isExtern(g,d.owner)&&(g.k(first-1)==')'||g.k(first-2)=='@'||g.eq(first-1,W("priv"))))d.intrinsic=d.name;
 if(!d.intrinsic&&c.at('{')&&g.eq(g.heads[d.owner],W("service"))){d.body=c.p;c.skip();}
 d.end=c.p;
 if(!d.body&&!c.take(';')&&!c.at('}')&&!parted(g,c.p,first))g.fail(3,c.p);
 }else if(!d.intrinsic&&d.tag!=Const&&d.tag!=Refined){
 if(c.p>=stop){g.fail(2,c.p);return;}
 d.body=c.p;c.skip();d.end=c.p;}
 if(!nested){between(c,stop);d.spaces=c.spaces;}
 else marks(c);
 if(nested&&!g.r->error&&c.p!=stop&&!(c.at('}')&&g.t[c.p].mate<first)&&!(d.tag==Fn&&g.word(c.p)==W("let")))g.fail(5,c.p);
 if(d.tag==Fn&&!nested&&!dotted&&g.eq(d.name,"main")){atomicMax(&g.r->shared->entry,i);atomicMax(&g.r->shared->main,d.end-d.begin);}}
KERNEL void items(Job g){
 INDEX+g.base;if(i>=max(g.base+1,g.r->nf))return; // most workers have no item, and leave after one load
 Report localReport;if(!g.worker(localReport,false))return;
 if(g.r->nf==g.base){g.fail(6,g.from);return;}
 Head d={};d.owner=-1; // built in registers and stored once, at the end
 // Others may read an item of the library even if it fails.
 U*failure=&g.d[i].failure;if(g.keeps()){g.d[i]={};localReport.own=failure;}
 item(g,i,d);
 if(g.keeps())d.failure=*failure;
 (Head&)g.d[i]=d;}
// The operation of a service or layer with this name, or -1.
D int operation(Job&g,int owner,int name){
 for(int j=owner+1;j<=owner+g.d[owner].ops;j++)if(g.same(g.d[j].name,name))return j;
 return -1;}
D void needs(Cursor&c,Decl&d){
 if(!c.eat(W("needs")))return;
 c.expect('{');
 do{
 int io=c.sys("Stdio")?1:c.sys("Env")?2:c.sys("Fs")?4:c.sys("Clock")?8:c.sys("Host")?15:0; // see lower_sys.cuh
 if(io){d.io|=io;continue;}
 int x,s=c.path(x);
 if(s<0||c.d[s].tag!=Service){c.fail(9,x);return;}
 for(int j=0;j<d.needs;j++)if(d.need[j]==s){c.fail(7,c.p-1);return;}
 if(d.needs==MaxNeeds){c.fail(8,c.p-1);return;}
 d.need[d.needs++]=s;
 }while(c.take(',')&&!c.r->error);
 c.expect('}');}
D void fields(Cursor&c,Decl&d){
 c.expect('(');
 while(!c.take(')')&&!c.r->error){
 if(d.count==MaxFields){c.fail(8,c.p);return;}
 if(d.tag==Sig&&d.intrinsic){c.take(Dots);if(c.take('@')){if(!c.eq(c.p,"ptr"))c.fail(3,c.p);c.p++;}}
 if(c.eat(W("mut")))d.muts|=1u<<d.count;else if(c.eat(W("move")))d.moves|=1u<<d.count;
 int j=d.count++;d.fields[j]=c.expect('a');c.expect(':');d.types[j]=c.type();if(c.view)d.views|=1u<<j;
 if(d.types[j]>=Composite&&c.types.kind(d.types[j])==Failing)d.forwardRow=true;
 if(!c.comma()){c.expect(')');break;}}}
// layer G = { A, B } or layer L(state): S, T needs { U } { operations }
D void layerHead(Cursor&c,Decl&d){
 bool group=c.take('=');
 if(group){d.tag=Group;c.expect('{');}
 else{if(c.at('('))fields(c,d);c.expect(':');}
 do{
 int x,j=c.path(x);
 // Whether j is a layer or a group is not settled yet, so the use site checks a member.
 if(j<0||(!group&&c.d[j].tag!=Service)){c.fail(9,c.p-1);return;}
 if(d.arity==MaxFields){c.fail(8,c.p-1);return;}
 d.params[d.arity++]=j;
 }while(!c.r->error&&c.take(',')&&!c.at('}'));
 if(group){c.expect('}');return;}
 needs(c,d);d.ret=U64;
 if(c.p!=d.body)c.fail(3,c.p);
 c.expect('{');if(!c.eq(c.p,W("let"))&&(d.ops?!c.eq(c.p,W("fn")):!c.at('}')))c.fail(3,c.p);
 // The lets stand between the operations. resolve evaluates them when the layer is provided.
 while(c.p<d.end-1&&!c.r->error){
 if(!c.eat(W("let"))){int m=c.t[c.p].mate;c.p=m>c.p?m+1:c.p+1;continue;}
 int j=d.count+d.slot;if(j==MaxFields){c.fail(8,c.p);return;}
 d.fields[j]=c.expect('a');for(int q=d.count;q<j;q++)if(c.same(d.fields[q],d.fields[j]))c.fail(7,d.fields[j]);
 c.expect(':');d.types[j]=c.type();if(!c.at('='))c.fail(3,c.p);
 d.slot++;}
 c.p=d.end;}
D bool owns(Job&g,int i){
 if(g.d[i].tag==Test)return true;
 for(unsigned p=Names::hash(g,g.d[i].name,g.d[i].member,g.d[i].space);;p++){
 int j=g.names.slot[p&g.names.mask];
 if(j==i)return true; // the usual case, without a look at the text
 if(j<0||g.named(j,g.d[i].name,g.d[i].member,g.d[i].space))return false;}}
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
KERNEL void signatures(Job g){
 WORK;
 if(d.tag==Fn&&d.owner<0&&!d.member&&d.space==d.inside&&i!=g.r->entry&&g.eq(d.name,"main")){g.fail(6,d.name);return;}
 if(g.base&&i==g.base&&g.r->entry<0)g.fail(6,g.from);
 if(d.tag!=Impl&&(d.owner<0?owns(g,i):operation(g,d.owner,d.name)==i)==false){g.fail(7,d.name);return;}
 Cursor c{g,d.begin,&d};d.arity=0;c.home=d.inside;c.file=d.file;
 implement(c,d,i);if(d.tag==Impl||g.r->error)return;
 // One slot in a trait operation's substitution vector is reserved for Self.
 if(d.tag==Trait){if(d.generics>=MaxFields)g.fail(8,d.name);return;}
 if(d.generics&&d.owner<0){
 if(i==g.r->entry){g.fail(6,d.name);return;}
 for(int q=d.generic;q;q=c.nextGeneric(q))for(int z=d.generic;z!=q;z=c.nextGeneric(z))if(g.same(q,z)){g.fail(7,q);return;}
 bounds(c,d);c.generics();}
 if(d.tag==Struct||d.tag==Enum){
 c.expect('{');
 while(!c.take('}')&&!g.r->error){
 if(d.count==MaxFields){g.fail(8,c.p);return;}
 if(d.tag==Struct&&g.k(c.p+1)=='a'&&!c.eat(W("pub"))&&c.eat(W("priv")))d.privs|=1u<<d.count;
 int j=d.count++;d.fields[j]=c.expect('a');
 for(int q=0;q<j;q++)if(g.same(d.fields[q],d.fields[j])){g.fail(7,d.fields[j]);return;}
 if(d.tag==Struct){
 d.params[j]=0;c.expect(':');d.types[j]=c.type();if(c.view)d.views|=1u<<j;
 if(c.take('=')){
 // The value ends at a comma, or at a line that starts the next field.
 d.params[j]=c.p;
 while(g.k(c.p)&&!c.at(',')&&!c.at('}')&&!(c.line(c.p)&&c.at('a')&&(g.k(c.p+1)==':'||g.eq(c.p,W("pub"))||g.eq(c.p,W("priv")))))
 if(g.t[c.p].mate>c.p&&!c.at('0'))c.skip();else c.p++;
 if(c.p==d.params[j])g.fail(3,c.p);}}
 else{
 d.types[j]=d.arity;
 int end=c.take('(')?')':c.take('{')?'}':0;
 if(end)do{
 if(d.arity==MaxFields){g.fail(8,c.p);return;}
 d.labels[d.arity]=0;
 if(end=='}'||(c.at('a')&&g.k(c.p+1)==':')){d.labels[d.arity]=c.expect('a');c.expect(':');}
 d.params[d.arity]=c.type();if(c.view)d.views|=1u<<d.arity;d.arity++;
 }while(!g.r->error&&c.comma()&&!c.at(end));
 if(end)c.expect(end);}
 if(!c.comma()&&!c.at('}'))g.fail(3,c.p);}
 return;}
 if(d.tag==Test){d.ret=Unit;return;}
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
 d.ret=c.take(Arrow)?c.type():Unit;if(c.view)d.views|=1u<<31;
 if(g.eq(c.p,W("from"))){c.p++;c.skip();}
 needs(c,d);
 if(c.eat(W("fails"))){failures(c,d);if(g.r->error)return;}
 if(d.forwardRow)d.fails=c.made(Cons,RowE,d.fails);
 d.fallible=d.fails!=0;
 if(d.tag==Sig&&g.d[d.owner].tag==Service){
 if(isExtern(g,d.owner)!=(d.intrinsic!=0))g.fail(3,c.p);
 if(d.intrinsic){if(d.intrinsic!=d.name)c.expect('=');c.p=d.end;}}
 if(d.tag==Fn){if(c.p!=(d.rules?d.rules:d.body))g.fail(3,c.p);c.p=d.end;}
 if(d.standard()){if(c.p!=d.body||d.needs||d.io)g.fail(3,c.p);c.p=d.end;}
 if(c.p!=d.end)g.fail(3,c.p);
 if(i==g.r->entry){
 if(d.count||(d.ret!=Unit&&d.ret!=Byte))g.fail(6,d.name);
 d.slot=d.needs;d.needs=0;}}
#include "parse.cuh"
