#pragma once
// Ownership: moves, views and exclusive access, one worker per function.
//
// Nodes are created in evaluation order, so a scan over the node array visits a
// program point after everything evaluated before it. Three linear passes:
//  1. backward: every parent tells its children how their value is used.
//  2. forward: collects items and rejects what needs no control flow.
//  3. forward: a may-analysis over the items, 64 at a time, one bit each. With more
//     than 64, each walk is limited to the statements that name their locals. Loops
//     need no iteration: a loop remembers which items its body uses before
//     killing them, and compares that with what reaches the back edge.
//
// An item is a moved place, or a pair (holder, lender) made by `let q = p`.
// Such a q only borrows until it is itself consumed, which then moves p.
// Strict: stored in a value. Keep: passed to a move parameter. Soft: assigned to a
// local. Yield: returned. Blend: one branch of a value whose other branch is fresh. Taken: the same, for a
// local whose lists are changed later. That takes the place, so the change cannot show in it.
enum Usage{ReadUse,SubUse,FieldUse,Strict,Keep,Soft,Yield,BindUse,Force,Lend,PatUse,Blend,Peek,Unused,Taken};
// Joint: the holder views one of several places, whichever branch ran.
// Lent: an item of `for q in mut p`, or what a call shows of a mut argument. Changing it changes p in place.
constexpr int Inside=1<<30; // see Owner::plan
constexpr int Handed=1<<30; // in the op of a node, see Owner::handed
// Ranged: a range of a slice. It may not be written, whatever it is a range of.
enum {HardView=1,ElementView=2,Joint=4,Lent=8,Ranged=16};
// Holders that are not locals. Owed: a linear local that must be consumed. Its place is
// the node that binds it, or -1-parameter.
// Passed: an element of an array that a call reads. It is a view until the call runs.
constexpr int Moved=-1,LoopSource=-2,Owed=-3,Passed=-4;
// An ElseFrame lies below the frame of a for loop with an else and collects what breaks out.
// A DrainFrame owes the unvisited suffix of a moved vector.
enum {LoopFrame=1,BodyFrame,TryFrame,BranchFrame,ElseFrame,DrainFrame};
struct Item{int holder,place,creator,flags,next;};
struct Place{int root,n,part[6];bool index;};
struct Flow{
 // gone: the place, or the lender through its holder, is moved out.
 // stale: the lender changed under the holder. held: the holder has this lender.
 // used: the lender was used after the borrow. fresh/bound: killed since the loop head.
 // later: a defer uses the place. failing: an errdefer does, or consumes the linear value.
 // out: the borrow happened on some path here.
 // named: `let b = a` and the like named the lender while the holder had it, see names().
 U named=0,out=0,gone=0,stale=0,held=0,used=0,fresh=~0ull,bound=~0ull,later=0,failing=0;
 D void join(const Flow&o){named|=o.named;out|=o.out;gone|=o.gone;stale|=o.stale;held|=o.held;used|=o.used;fresh&=o.fresh;bound&=o.bound;later|=o.later;failing|=o.failing;}
};
struct Frame{Flow saved,exit,back;U needs,reads,spoils,moves;int kind,start,outer;}; // outer: the loop, defer or closure around it, or -1
// Frame::moves: what the deferred actions of the frame move, see spoils().
// took: where the holder was consumed, or -1. suspect: where the holder was used after the lender was named, or 0.
// named: where that was. read: the lender is read again after that, so it was only copied. whole: more than this place was named.
// inside: the last tuple or list literal that took the place as an element, or 0. See readable().
// born is the declaration node of the root local, zero for a parameter.
// A node index already fits the 20 high bits of ctx. Keep Entry the same size.
struct Entry{int holder,creator,took,suspect,named,inside;unsigned born:30,read:1,whole:1;Place place;};
// What Decl::facts keeps, each once it is known. Below Known: see stores().
constexpr U Known=1ull<<32,Sound=1ull<<33,AllBits=1ull<<35; // the bit above Sound and AllBits: known not to be so. Bit 37 is HasLinear
constexpr unsigned Behind=0xffff0000;
// A long function asks about the same few types again and again, so it remembers its
// answers, in a table with a place for every 8 to 16 nodes, so that more types do not wear it out.
// what: for plain, copies and linear one bit that the answer is known and above it the answer.
struct Seen{int ty,what;};
constexpr int LongBody=1024;
D int answersRoom(int nodes){return nodes>LongBody?2<<(28-__clz(nodes)):0;}
struct Holder{int decl;const Holder*up;};
struct Learning{int n,decl[32];unsigned set[32];};
struct Owner:Job{
 Function*h;Decl*self;int*ctx,*role;Item*items;int n,room;
 unsigned copied; // bit i: type parameter i is Copy
 int steps; // taken through types, see far()
 // Where a local is last named, or -1 when that is in a loop, a closure or a deferred action, or null
 // without room for it. It lies where the last items would be.
 int*until;
 bool scoped=false;
 bool mixed; // some call may change what another of its arguments shows, see crossed()
 bool hasMut; // there is a `mut` argument
 // A call changes a mut argument only where the callee writes it. Most functions are right without knowing that,
 // so the first walk takes all of it as written. doubt: a callee's tree could tell more. exact: the second walk
 // looks there, see spares() and own().
 bool exact,doubt;
 bool closures; // the function has some
 bool lists; // changed() has left marks in scope
 int walked; // nodes of callees seen so far
 D Node&node(int j){return h->tree[j];}
 // Arithmetic, comparisons and literals: usage and collect have nothing to do there. From And on, which opens
 // a frame, and Range, which is a place, they do.
 D bool inert(int op){return op<And||op==Literal;}
 D int mode(int j){return ctx[j]&15;}
 // ctx: usage in 4 bits, frames that open here in 4x2 bits, then a node.
 D int aux(int j){return ctx[j]>>12;}
 D void put(int j,int m,int about=0){if(j>0)ctx[j]=(ctx[j]&0xff0)|m|about<<12;}
 D bool step(int op){return op==Member||op==Index||op==Range;}
 // The local at the root of a place, or -1 when the value is a temporary.
 D int root(int j){
 while(step(node(j).op))j=node(j).a;
 return node(j).op==Var?node(j).b-1:-1;}
 D int strip(int j){while(node(j).op==Mut||node(j).op==Move)j=node(j).a;return j;}
 D Place place(int j){
 Place p{-1,0,{},false};int deep=0;
 for(int q=j;step(node(q).op);q=node(q).a)deep+=node(q).op!=Member||(node(q).c&~Viewed);
 p.n=deep<6?deep:6;
 for(;step(node(j).op);j=node(j).a){
 Node&v=node(j);if(v.op==Member&&!(v.c&~Viewed))continue; // .len reads the whole value
 if(v.op!=Member)p.index=true;
 if(--deep<6)p.part[deep]=v.op==Member?v.c&~Viewed:-1;}
 p.root=node(j).b-1;return p;}
 // True when a is b or contains it.
 D bool covers(const Place&a,const Place&b){
 if(a.n>b.n)return false;
 for(int q=0;q<a.n;q++)if(a.part[q]!=b.part[q])return false;
 return true;}
 D bool overlap(const Place&a,const Place&b){return covers(a,b)||covers(b,a);}
 // A refined type is its base type here, and a literal still without a type is a number.
 D int base(int ty){
 if(loose(ty))return U64;
 // Bounded, because a declaration may name itself.
 for(int n=0;n<16&&ty>=Named&&ty<Open&&d[ty-Named].tag==Refined;n++)ty=d[ty-Named].types[0];
 return ty;}
 // Plain values hold no owner: a value of this type may be duplicated bit by bit. Either all of it is
 // copied, or all of it is bits; a parameter of the function may be copied but is never known to be bits.
 D __noinline__ bool plain(int ty){
 ty=base(ty);
 if(ty<Named)return param(ty)?copied>>(ty-Param)&1:ty!=Str;
 return remembers(ty)?recall(ty,0):plainAll(ty);}
 D bool plainAll(int ty){return (ty>=Composite&&copiesParts(ty,0))||walk(ty,true,nullptr,0);}
 // The table lies between role and the items. Its first entry counts the others. It takes the first
 // types asked about until it is three quarters full and drops none: numbers of types differ from run
 // to run, so nothing the bound below depends on may follow from where a type lies.
 D bool remembers(int ty){return h->nn>=LongBody&&ty>=Composite;}
 // The answer for plain, copiesParts or linear, bit 0, 2 or 4. Apart from them, because most functions
 // are short and must not pay for it.
 D __noinline__ bool recall(int ty,int bit){
 Seen*all=(Seen*)(role+h->nn+1),*s=nullptr;int shift=4+__clz(h->nn+1),mask=~0u>>shift;
 for(int q=ty*0x9E3779B1u>>shift;;q=q+1&mask){
 if(!q)continue;
 if(!all[q].ty&&all->what<mask-mask/4){all->what++;all[q].ty=ty;}
 if(all[q].ty==ty)s=all+q;
 if(s||!all[q].ty)break;}
 if(s&&s->what>>bit&1)return s->what>>bit&2;
 bool yes=!bit?plainAll(ty):bit==2?copiesAll(ty,0):linearAll(ty,0);
 if(s&&!r->error)s->what|=(1|yes<<1)<<bit;
 return yes;}
 // What a declaration is does not depend on who asks, so it is found once and kept in Decl::facts. Types
 // may name themselves or fan out widely; without that, a walk would take each path through them.
 // Only what is nested absurdly deep or wide is refused, never answered wrongly. free: inside a
 // declaration, where another function may have been first, so the steps are not counted.
 D bool far(int level,bool free=false){
 if(level<=70&&(free||++steps<(1<<16)+16*min(h->nn,1<<26)))return false; // ordinary lines take up to 3 a node
 fail(8,self->name);return true;}
 // all: a value of type ty is nothing but bits. Otherwise: ty may lie in a type that is copied, so it is
 // copied as well, and copying comes to an end, because no such type stores itself. A derive that says
 // otherwise is wrong and has no effect here. up: the declarations around ty, whose own parameters
 // stand for arguments already looked at.
 D __noinline__ bool walk(int ty,bool all,const Holder*up,int level){
 ty=base(ty);
 if(ty<Named)return param(ty)?!all||up:ty!=Str;
 if(ty<Open)return declared(ty-Named,all,up,level);
 if(far(level,up))return false;
 int kind=types.kind(ty);
 if(kind==FnOf||kind==BareFnOf||kind==SimdOf)return true;
 if(kind==ArrayOf||kind==OptionOf||kind==ResultOf)
 return walk(types.a(ty),all,up,level+1)&&(kind!=ResultOf||walk(types.b(ty),all,up,level+1));
 if(kind!=TupleOf&&kind!=Instance)return !all&&(kind==SliceOf||kind==Failing);
 unsigned held=~0u;
 if(kind==Instance){
 int decl=types.a(ty)-Named;if(!declared(decl,all,up,level))return false;
 held=storedBy(decl);}
 for(int q=kind==Instance?types.b(ty):types.a(ty);q;q=types.b(q),held=kind==Instance?held>>1:held)if(held&1&&!walk(types.a(q),all,up,level+1))return false;
 return true;}
 D __noinline__ bool declared(int decl,bool all,const Holder*up,int level){
 Decl&v=d[decl];
 if(v.flags&Copied)all=false;
 else if(!all)return false;
 else if(v.flags&Linear)return false;
 U yes=all?AllBits:Sound,no=yes<<1,known=v.facts;
 if(known&(yes|no))return known&yes;
 for(const Holder*p=up;p;p=p->up)if(p->decl==decl)return false;
 if(far(level,true))return false;
 Holder here{decl,up};
 int count=v.tag==Struct?v.count:v.arity;Members&parts=v.tag==Struct?v.types:v.params;
 // A field written `view str` is a view, which is copied like a slice.
 for(int q=0;q<count;q++)if((all||parts[q]!=Str||!viewField(v,q))&&!walk(parts[q],all,&here,level+1)){if(!r->error)atomicOr(&v.facts,no);return false;}
 atomicOr(&v.facts,yes);return true;}
 // The type parameters whose values lie in a value of type ty, a bit each, and 16 bits further up those
 // that lie in it or behind a slice in it. A parameter that no field uses is in neither.
 // open: the declarations being worked out, or null.
 D __noinline__ unsigned stores(int ty,Learning*open=nullptr,int level=0){
 if(ty<Composite)return param(ty)?0x10001u<<(ty-Param):0;
 if(lowStack()||far(level,open))return 0;
 int kind=types.kind(ty);unsigned set=0;
 if(kind==TupleOf){for(int q=types.a(ty);q;q=types.b(q))set|=stores(types.a(q),open,level+1);return set;}
 if(kind==Instance){
 unsigned held=storedBy(types.a(ty)-Named,open);
 for(int q=types.b(ty);q;q=types.b(q),held=held>>1&0x7fff7fff)if(held&0x10001)set|=stores(types.a(q),open,level+1)&(held&1?~0u:Behind);
 return set;}
 if(kind==SliceOf)return stores(types.a(ty),open,level+1)&Behind;
 // A buffer owns its elements, including the items of Vec<T>.
 if(kind!=OptionOf&&kind!=ResultOf&&kind!=ArrayOf&&kind!=BufOf)return 0;
 return stores(types.a(ty),open,level+1)|(kind==ResultOf?stores(types.b(ty),open,level+1):0);}
 // The same for the type parameters of a declaration and a value of it.
 D unsigned storedBy(int decl,Learning*open=nullptr){
 U known=d[decl].facts;if(known&Known)return known;
 if(!open)return learn(decl);
 for(int q=0;q<open->n;q++)if(open->decl[q]==decl)return open->set[q];
 if(open->n==32){fail(8,self->name);return 0;}
 open->decl[open->n]=decl;open->set[open->n++]=0;return 0;}
 // Declarations may name each other, so the sets of all of them grow together until none does.
 D __noinline__ unsigned learn(int decl){
 Learning open;open.n=1;open.decl[0]=decl;open.set[0]=0;
 for(bool more=true;more&&!r->error;){
 int n=open.n;more=false;
 for(int i=n;i--;){
 Decl&v=d[open.decl[i]];unsigned set=0;
 int count=v.tag==Struct?v.count:v.arity;Members&parts=v.tag==Struct?v.types:v.params;
 for(int q=0;q<count;q++)if(parts[q]<Named||parts[q]>=Composite)set|=stores(parts[q],&open,1);
 if(set!=open.set[i]){open.set[i]=set;more=true;}}
 if(open.n>n)more=true;}
 if(!r->error)for(int i=0;i<open.n;i++)atomicOr(&d[open.decl[i]].facts,Known|open.set[i]);
 return open.set[0];}
 // Passing or storing one of these leaves the original usable. A struct says so itself, and a generic
 // one is copied only when the arguments it stores are.
 D bool copies(int ty,int level=0){
 ty=base(ty);
 if(ty<Named)return plain(ty);
 if(ty<Open)return d[ty-Named].flags&Copied&&declared(ty-Named,false,nullptr,0);
 return copiesParts(ty,level);}
 D __noinline__ bool copiesParts(int ty,int level){
 return !level&&remembers(ty)?recall(ty,2):copiesAll(ty,level);}
 D bool copiesAll(int ty,int level){
 if(far(level))return false;
 int kind=types.kind(ty);
 if(kind==OptionOf||kind==ResultOf)return copies(types.a(ty),level+1)&&(kind==OptionOf||copies(types.b(ty),level+1));
 if(kind==TupleOf||kind==Instance){
 unsigned held=~0u;
 if(kind==Instance){int decl=types.a(ty)-Named;if(!(d[decl].flags&Copied)||!declared(decl,false,nullptr,0))return false;held=storedBy(decl);}
 for(int q=kind==Instance?types.b(ty):types.a(ty);q;q=types.b(q),held=kind==Instance?held>>1:held)if(held&1&&!copies(types.a(q),level+1))return false;
 return true;}
 return kind==SliceOf||kind==FnOf||kind==BareFnOf||kind==SimdOf||(kind==ArrayOf&&plain(types.a(ty)));}
 // What the caller lent, passed to a move parameter without `move`, needs a type known to be copied.
 D bool unwritten(int j){
 int id=root(j);return kept(id)&&role[j]<0&&node(-role[j]).op==Call&&(types.isSlice(node(j).ty)||stores(node(j).ty)&Behind||(node(j).ty>=Named&&(node(j).ty<Open||types.kind(node(j).ty)==Instance)&&holds(*this,node(j).ty,true)));}
 D __noinline__ bool linear(int ty,int level=0){return !level&&remembers(ty)?recall(ty,4):linearAll(ty,level);}
 D bool linearAll(int ty,int level){
 int kind=types.kind(ty);
 if(kind&&far(level))return false;
 if(kind==OptionOf||kind==ArrayOf)return linear(types.a(ty),level+1);
 if(kind==ResultOf)return linear(types.a(ty),level+1)||(types.a(ty)!=types.b(ty)&&linear(types.b(ty),level+1));
 if(kind==TupleOf)for(int q=types.a(ty);q;q=types.b(q))if(linear(types.a(q),level+1))return true;
 int decl=(kind==Instance?types.a(ty):ty)-Named;
 if(decl<0||decl>=Open-Named)return false;
 if(d[decl].flags&Linear)return true;
 if(d[decl].tag!=Enum)return false;
 if(kind==Instance){
 unsigned held=storedBy(decl);
 int slot=0;for(int q=types.b(ty);q;q=types.b(q),held>>=1,slot++)if(held&1&&linear(types.a(q),level+1)&&ownsParam(d[decl],slot))return true;}
 return d[decl].facts&HasLinear;}
 // Whether a payload of enum s stores its type parameter other than behind a view.
 D __noinline__ bool ownsParam(Decl&s,int slot){
 for(int q=0;q<s.arity;q++)if(!(q<60&&s.views>>q&1&&sole(s.params[q]))&&stores(s.params[q])>>slot&1)return true;
 return false;}
 // What payloadGraph() found out about a declaration.
 D bool owing(int id){const Decl&v=d[id];return v.flags&Linear||((v.tag==Enum||v.tag==Struct)&&v.facts&HasLinear);}
 // Visit only the syntax of this field. Named dependencies are worklist
 // edges, including those reached through stored generic arguments.
 // at: where the text of the type begins if a `view` is in it, else 0. What is behind one is not owned.
 D __noinline__ bool payloadField(int ty,int2*graph,int&edge,int end,int at=0){
 if(ty<Named||r->error||lowStack()||(!graph&&far(0))||(at&&eq(at,"view")))return false;
 at=at?partText(ty,at):0;
 int k=types.kind(ty);
 if(k==OptionOf||k==ArrayOf||k==BufOf)return payloadField(types.a(ty),graph,edge,end,at);
 if(k==ResultOf)return payloadField(types.a(ty),graph,edge,end,at)||payloadField(types.b(ty),graph,edge,end,at?afterComma(at):0);
 if(k==TupleOf||k==Instance){
 unsigned held=k==Instance?storedBy(types.a(ty)-Named):~0u;
 for(int q=k==Instance?types.b(ty):types.a(ty);q;q=types.b(q),held>>=1){
 const int part=types.a(q);if(held&1&&part>=Named&&(graph||at||part>=Open?payloadField(part,graph,edge,end,at):owing(part-Named)))return true;
 if(at)at=afterComma(at);}
 if(k==Instance)ty=types.a(ty);}
 if(ty<Named||ty>=Open)return false;
 int id=ty-Named;
 if(!graph||id<Job::base)return owing(id);
 if(d[id].flags&Linear)return true;
 if(d[id].tag!=Enum&&d[id].tag!=Struct)return false;
 if(edge>=end){fail(8,self->name);return false;}
 int index=edge++;
 graph[index]={int(self-d)-Job::base,atomicExch(&graph[id-Job::base].x,index)};
 return false;}
 D Place where(const Item&i){
 if(i.holder!=Owed)return place(i.place);
 int id=-1-i.place;if(id<0)id=node(i.place).op==Let?node(i.place).c-1:node(i.place).b-1;
 return {id,0,{},false};}
 D bool layered(int id){return id>=0&&h->locals[id].ref==LayerState;}
 D bool readOnly(int id){return layered(id)||(id<self->count&&!((self->muts|self->moves)>>id&1));}
 // What the caller or the layer keeps.
 D bool kept(int id){return layered(id)||(id<self->count&&!(self->moves>>id&1));}
 // The arrays of this function are too small. The whole compile runs again with larger ones, see own().
 D __noinline__ void small(){fail(ShortBody,self->name);}
 D void add(int holder,int at,int creator,int flags){
 if(n>=room&&until){until=nullptr;room+=(h->nl+4)/5;}
 if(n>=room){small();return;}
 items[n]={holder,at,creator,flags,-1};
 if(holder>=0){items[n].next=h->scope[holder]-1;h->scope[holder]=n+1;}
 n++;}
 // holder now views the place at, and everything that place itself views.
 D __noinline__ void lend(int holder,int at,int creator,int flags,bool direct=true){
 int from=root(at);if(from<0||from==holder)return;
 if(direct)add(holder,at,creator,flags);
 for(int q=h->scope[from]-1;q>=0&&!r->error;q=items[q].next)add(holder,items[q].place,creator,items[q].flags|(flags&(ElementView|Joint|Lent|Ranged)));}
 // The leftmost, so first evaluated, node below j.
 D int first(int j){
 for(;;){
 Node v=node(j);int down=v.a;v.op&=~Handed; // another worker may be at handed() in this tree
 if(v.op==Call)down=v.b>0?v.b:v.a;
 else if(v.op==TypeName)down=0;
 else if((v.op==Provide||v.op==Build)&&!down)down=v.b;
 else if(v.op==ParamDecl||v.op==Empty||v.op==Literal||v.op==Part||v.op==Var)down=0;
 else if((v.op==Loop||v.op==Rule||v.op==Contract)&&!down)down=v.b;
 else if(v.op==Closure||v.op==TaskFork||v.op==TaskScope)down=v.b;
 if(down<=0)return j;
 j=down;}}
 // The declaration a call runs, or -1. With b -1 it is a std.sys service, whose number is in c.
 D int callee(const Node&v){return v.op==Call&&v.b!=-1?v.c-1:-1;}
 // A call on a receiver passes it as the first argument. A conversion such as `x.to_u64()` runs no declaration.
 D int receiver(const Node&v){
 if(v.b<=0||v.c<=0)return 0;
 int n=1;for(int z=v.a;z;z=node(z).next)n++;
 return n==d[v.c-1].count&&(d[v.c-1].tag==Fn||d[v.c-1].tag==Sig)?v.b:0;}
 D void open(int body,int kind){
 int&c=ctx[first(body)];
 for(int q=4;q<12;q+=2)if(!(c>>q&3)){c|=kind<<q;return;}
 fail(8,node(body).pos);}
 // Whether some branch of j yields a value of its own, and some branch a place.
 D __noinline__ int leaves(int j,int level=0){
 Node&v=node(j);if(!j||v.ty==Bottom||level>40)return 0;
 if(v.op==Block){int z=v.a;while(z&&node(z).next)z=node(z).next;return leaves(z,level+1);}
 if(v.op==If)return leaves(v.b,level+1)|leaves(v.c,level+1);
 if(v.op==Match){int seen=0;for(int z=v.b;z;z=node(z).next)seen|=leaves(node(z).a,level+1);return seen;}
 return (v.op==Var||step(v.op))&&root(j)>=0?1:2;}
 // Whether j makes a value that no place holds yet.
 D bool fresh(int j){
 int op=node(j).op;
 return op==TaskFork||op==Try||op==Move||op==Call||op==CallOf||op==Build||op==Tuple||op==Vector||op==Gather||op==Variant||(op==Propagate&&root(strip(node(j).a))<0);}
 // The first node that a loop, closure, rule or deferred action v runs more than once or at another time, else 0.
 D int body(const Node&v){
 switch(v.op){
 case For:case ForIn:return v.b+1;
 case While:case Defer:return first(v.a);
 case Loop:case TaskFork:case Closure:return first(v.b);
 case Rule:return v.b?first(v.b):0;}
 return 0;}
 // Whether a pattern only borrows from the place j: a part of something, or a parameter that is not `move`.
 // A whole local of this function is taken apart instead, also without the word move.
 D bool onlyShown(int j){
 int id=root(j);return id>=0&&(node(j).op!=Var||kept(id));}
 // Whether this match takes a linear struct apart in every arm. That consumes it, unless it only
 // shows a parameter to read.
 D bool opened(const Node&v){
 if(!linear(node(v.a).ty)||onlyShown(v.a))return false;
 for(int z=v.b;z;z=node(z).next)if(node(node(z).b).op!=PatStruct)return false;
 return true;}
 // A pattern can descend through generic payloads. Keep their type argument
 // lists on the current path instead of constructing substituted types.
 struct Args{int ty;unsigned mask;const Args*outer;};
 D int typeArgument(int ty,int slot){
 if(types.kind(ty)!=Instance)return slot?types.b(ty):types.a(ty);
 int q=types.b(ty);while(q&&slot--)q=types.b(q);
 return types.a(q);}
 D bool needsDrop(int ty,const Args*args){
 return linear(ty)||(args&&args->mask&&(stores(ty)&args->mask));}
 // A tuple pattern is irrefutable if all its leaves bind or ignore a value.
 // Its pattern nodes are contiguous in postorder.
 D bool totalPattern(int j){
 if(!j)return true;
 int start=j;while(node(start).op==PatTuple&&node(start).a)start=node(start).a;
 for(;start<=j;start++){
 Node&v=node(start);
 if(v.op!=PatTuple&&v.op!=PatWild&&(v.op!=PatBind||!v.b))return false;}
 return true;}
 // Whether ty holds its parts in one place, so that a view in its text stands before all it can own.
 D bool sole(int ty){
 int k=types.kind(ty);
 for(int n=0;n<8&&(k==OptionOf||k==ArrayOf||k==BufOf);n++){ty=types.a(ty);k=types.kind(ty);}
 return k!=OptionOf&&k!=ArrayOf&&k!=BufOf&&k!=ResultOf&&k!=TupleOf&&k!=Instance;}
 // The part of a type's text after the next comma, or 0.
 D int afterComma(int q){
 for(int deep=0;;q++){
 int c=k(q);
 if(c=='('||c=='['){q=t[q].mate;continue;}
 if(c=='<')deep++;
 else if(c=='>'){if(!deep--)return 0;}
 else if(c==','&&!deep)return q+1;
 else if(!c||c==')'||c==']'||c=='{'||c=='=')return 0;}}
 // Where the text of the first part of type ty begins, if the text at token `at` spells the type out, else 0.
 D int partText(int ty,int at){
 int kind=types.kind(ty),c=k(at);
 if((kind==TupleOf&&c=='(')||(kind==ArrayOf&&c=='['))return at+1;
 return (kind==OptionOf||kind==ResultOf)&&c=='a'&&k(at+1)=='<'?at+2:0;}
 // Where the type of a field, or of a payload of an enum, is written if a `view` is in it, else 0.
 D __noinline__ int slotText(Decl&s,int slot,bool variant){
 if(slot>=60||!(s.views>>slot&1))return 0;
 int name=variant?s.labels[slot]:s.fields[slot];
 if(name)return k(name+1)==':'?name+2:0;
 int tag=0;while(tag<s.count&&slot>=s.types[tag]+s.width(tag))tag++;
 if(tag==s.count||k(s.fields[tag]+1)!='(')return 0;
 int at=s.fields[tag]+2;for(int q=slot-s.types[tag];q--&&at;)at=afterComma(at);
 return at;}
 // Whether all that type ty, written at token `at`, can own is behind a `view`.
 D __noinline__ bool onlyViews(int ty,int at,const Args*args,int level=0){
 if(!needsDrop(ty,args)||eq(at,"view"))return true;
 if(level>8||lowStack())return false;
 int kind=types.kind(ty);at=partText(ty,at);if(!at)return false;
 if(kind==TupleOf){
 for(int q=types.a(ty);q;q=types.b(q)){if(!at||!onlyViews(types.a(q),at,args,level+1))return false;at=afterComma(at);}
 return true;}
 if(!onlyViews(types.a(ty),at,args,level+1))return false;
 if(kind!=ResultOf)return true;
 at=afterComma(at);return at&&onlyViews(types.b(ty),at,args,level+1);}
 // The same for a field of a struct, or for a payload of an enum.
 D __noinline__ bool lentSlot(Decl&s,int slot,bool variant,const Args*args){
 if(slot>=60||!(s.views>>slot&1))return false;
 int ty=variant?s.params[slot]:s.types[slot];if(sole(ty))return true;
 int at=slotText(s,slot,variant);return at&&onlyViews(ty,at,args);}
 // A top-level alternative covers a variant only if its fields cannot fail.
 D __noinline__ void remainder(int first,Decl&s,const Args*args){
 U covered[MemberWords]={};
 for(int z=first;z;z=node(z).next){
 Node&v=node(z);if(v.op!=PatVariant)continue;
 bool full=true;
 for(int q=v.a;q;q=node(q).next){
 int p=v.c&2?node(q).a:q;
 if(!totalPattern(p))full=false;}
 if(full){int k=memberOf(*this,s,v.pos);if(k>=0)covered[k/64]|=1ull<<(k%64);}}
 for(int k=0;k<s.count;k++)if(!(covered[k/64]>>(k%64)&1)){
 if(s.flags&Linear){fail(17,node(first).pos);return;}
 for(int q=0;q<s.width(k);q++)if(needsDrop(s.params[s.types[k]+q],args)&&!lentSlot(s,s.types[k]+q,true,args)){fail(17,node(first).pos);return;}}}
 // A consuming pattern cannot discard a linear field. For a refutable binding the
 // failure path drops the subject too, so it must carry no remaining obligation.
 D __noinline__ void parts(int j,int ty,bool test=false,int level=0,const Args*args=nullptr){
 if(r->error||far(level))return;
 if(level>40){fail(8,self->name);return;}
 Node v=node(j);ty=base(ty);
 while(param(ty)&&args){ty=typeArgument(args->ty,ty-Param);args=args->outer;}
 if(v.op==PatBind)return;
 if(v.op==PatOr){
 for(int z=v.a;z;z=node(z).next)parts(z,ty,test&&z==v.a,level+1,args);
 return;}
 if(v.op==PatTuple&&types.kind(ty)==TupleOf){
 for(int z=v.a,q=types.a(ty);z&&q;z=node(z).next,q=types.b(q))
 if(node(z).op!=PatBind&&needsDrop(types.a(q),args))parts(z,types.a(q),false,level+1,args);
 return;}
 if(v.op!=PatStruct&&v.op!=PatVariant){if(needsDrop(ty,args))fail(17,v.pos);return;}
 if(level&&v.op==PatStruct){fail(17,v.pos);return;}
 Args here{ty,0,args};
 int kind=types.kind(ty);
 if(kind==Instance)ty=types.a(ty);
 else if(kind==OptionOf||kind==ResultOf)ty=Named+(kind==OptionOf?OptionItem:ResultItem);
 if(ty<Named||ty>=Open)return;
 Decl&s=d[ty-Named];bool variant=v.op==PatVariant;
 for(int k=0;k<s.generics;k++)if(needsDrop(typeArgument(here.ty,k),args))here.mask|=1u<<k;
 int start=0,n=s.count;
 if(variant){
 int tag=0;while(tag<s.count&&!same(v.pos,s.fields[tag]))tag++;
 if(tag==s.count)return;
 start=s.types[tag];n=s.width(tag);
 if(test&&needsDrop(here.ty,args))remainder(j,s,&here);}
 bool named=!variant||(v.c&2);
 for(int q=0,z=v.a;q<n&&!r->error;q++){
 if(named){
 int name=variant?s.labels[start+q]:s.fields[q];
 z=v.a;while(z&&!same(node(z).pos,name))z=node(z).next;}
 int sub=z&&named?node(z).a:z;
 if(!z||(sub&&node(sub).op!=PatBind)){
 int part=variant?s.params[start+q]:s.types[q];
 if(needsDrop(part,&here)&&!lentSlot(s,variant?start+q:q,variant,&here)){
 if(!z)fail(17,v.pos);
 else parts(sub,part,false,level+1,&here);}}
 if(!named&&z)z=node(z).next;}}
 // The `loop` that a break at j leaves, or 0 when it is another kind or far away.
 D __noinline__ int loopAround(int j){
 for(int q=j+1;q<=h->nn&&q<j+4096;q++)if(int op=node(q).op;op==Loop||op==While||op==For||op==ForIn)
 if(int from=body(node(q));from&&from<=j)return op==Loop?q:0;
 return 0;}
 // A borrow ends at the call. A temporary carrying a linear value
 // would have no owner left to consume it afterwards.
 // lent: where the text of the parameter's type begins when it has a `view`, which the type itself does not
 // keep, or 0. Nothing may be owned beside that view. What a place gives for it is shown, not owned.
 D __noinline__ void temporary(int j,int lent){
 while(j&&!r->error){
 Node&v=node(j);
 if(v.op==Mut||v.op==Typed){j=v.a;continue;}
 if(v.op==Block){j=v.a;while(j&&node(j).next)j=node(j).next;continue;}
 if(v.ty<Named)return;
 int source=j;while(step(node(source).op))source=node(source).a;
 // A layer parameter is named too, even though it has no local slot.
 if(node(source).op==Var)return;
 int dest=callee(v);
 if(dest>=0&&d[dest].views>>ViewResult)return;
 // A null graph queries the completed flags without adding edges.
 int unused=0;
 if(!payloadField(v.ty,nullptr,unused,0))return;
 if(lent){
 if(lent>0&&owns(v.ty,lent)){fail(17,v.pos);return;}
 lent=-1; // all of it is shown
 if(lowStack())return;
 if(v.op==If){borrowed(v.b,lent);j=v.c;continue;}
 if(v.op==Match){for(int z=v.b;z;z=node(z).next)borrowed(node(z).a,lent);return;}
 bool made=v.op==Variant||(dest>=0&&d[dest].tag==Enum);
 if(made&&!v.a)return;
 if(dest>=0&&!made&&d[dest].views>>ViewNamed&1)return;
 // The fields of a struct have their own `view`, except for what its type arguments say.
 bool generic=v.op==Build&&types.kind(v.ty)==Instance,named=generic||(v.op==Variant&&v.b==2);
 if(v.a&&(made||v.op==Tuple||generic)){
 for(int z=v.a;z;z=node(z).next)borrowed(named?node(z).a:z,lent);
 return;}}
 fail(17,v.pos);
 return;}}
 // Most arguments are numbers, which owe nothing.
 D void borrowed(int j,int lent=0){
 const Node&v=node(j);
 if(v.ty>=Named||v.op==Mut||v.op==Typed||v.op==Block)temporary(j,lent);}
 // Where the text of the type of parameter q begins, if a `view` is in it.
 D int lentTo(Decl&f,int q){
 if(q>=60||!(f.views>>q&1))return 0;
 int at=f.fields[q]+1;return k(at)==':'?at+1:0;}
 // Whether a value of type ty, written at token `at`, can own a linear value: in some part that is no `view`.
 // A text that does not fit the type, as another name for it, counts as one without a view.
 D __noinline__ bool owns(int ty,int at,int level=0){
 if(eq(at,"view"))return false;
 int kind=types.kind(ty),unused=0;
 if(level>8||lowStack())return true;
 if(kind==TupleOf&&k(at)=='('){
 at++;for(int q=types.a(ty);q;q=types.b(q)){if(!at||owns(types.a(q),at,level+1))return true;at=afterComma(at);}
 return false;}
 if(kind==ArrayOf&&k(at)=='[')return owns(types.a(ty),at+1,level+1);
 if((kind==OptionOf||kind==ResultOf||kind==Instance)&&k(at)=='a'){
 while(k(at+1)=='.'&&k(at+2)=='a')at+=2;
 if(k(at+1)=='<'){
 at+=2;
 if(kind==OptionOf)return owns(types.a(ty),at,level+1);
 if(kind==ResultOf){int e=afterComma(at);return !e||owns(types.a(ty),at,level+1)||owns(types.b(ty),e,level+1);}
 int decl=types.a(ty)-Named;unsigned held=storedBy(decl);
 if(d[decl].flags&Linear||d[decl].facts&HasLinear)return true;
 for(int q=types.b(ty);q;q=types.b(q),held>>=1){if(!at||(held&1&&owns(types.a(q),at,level+1)))return true;at=afterComma(at);}
 return false;}}
 return payloadField(ty,nullptr,unused,0);}
 D void indirect(int z,int list){
 for(;z&&list;z=node(z).next,list=types.b(list)){
 if(types.kind(list)==ConsMove)put(z,Keep);
 else borrowed(z);}}
 // Pass 1.
 D void changed(int j){if(int id=root(strip(j));id>=0){h->scope[id]=1;lists=true;}}
 D void usage(){
 Node*const all=h->tree;auto node=[all](int j)->Node&{return all[j];}; // h stays the same here, so this is read once
 int*z=ctx,*end=role+h->nn+1; // role lies behind ctx
 if((U)z&4)*z++=0;
 for(;z+1<end;z+=2)*(U*)z=0;
 if(z<end)*z=0;
 deferred=hasMut=lists=false;
 {int*const scope=h->scope,*const named=until;
#pragma unroll 1
 for(int j=h->nl;j-->0;){scope[j]=0;if(named)named[j]=0;}} // scope, until collect: whether the lists in a local are changed after this node
 int deep=0;bool late=false; // of the outermost body around j
 auto name=[&](int id,int j){if(until&&id>=0&&(late||!until[id]))until[id]=deep?-1:j;};
 put(h->root,Yield);
 for(int j=h->nn;j>0;j--){
 Node&at=node(j);
 if(int ty=base(at.ty);ty!=at.ty)at.ty=ty;
 if(inert(at.op))continue;
 if(j<deep){deep=0;late=false;}
 if(at.op==Var){name(at.b-1,j);continue;} // every second node
 Node v=at;int m=mode(j),about=aux(j);
 if(!deep&&(deep=body(v))){late=v.op==Defer||v.op==Rule;deferred|=late;}
 // A slot for a view takes what any branch shows, so nothing blends.
 if((v.op==If||v.op==Match)&&(m==BindUse||m==Yield)&&leaves(j)==3&&!types.isSlice(v.ty)&&!(m==Yield?self->views>>ViewResult:node(about).op==Let&&node(about).c&&annotated(node(about).c-1)))m=m==BindUse&&node(about).op==Let&&node(about).c&&h->scope[node(about).c-1]?Taken:Blend;
 switch(v.op){
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))name(h->ir[q-1].a,j);break;
 case Block:for(int z=v.a;z;z=node(z).next){if(!node(z).next)role[z]=-j;put(z,node(z).next?Unused:m,about);}break;
 case If:role[v.a]=role[v.b]=j;role[v.c]=-j;put(v.b,m,about);put(v.c,m,about);break;
 case Match:
 // A tuple written as the subject is matched part by part, unless an arm names all of it.
 role[v.a]=j;if(node(v.a).op==Tuple){
 bool whole=false;for(int z=v.b;z;z=node(z).next)whole|=node(node(z).b).op==PatBind;
 put(v.a,whole?Strict:SubUse);}
 else if(opened(v)){put(v.a,Force);for(int z=v.b;z;z=node(z).next)parts(node(z).b,node(v.a).ty);}
 else{
 put(v.a,Peek);
 if(fresh(v.a))for(int z=v.b;z;z=node(z).next){
 if(node(z).c&&linear(node(v.a).ty))fail(17,v.pos);
 parts(node(z).b,node(v.a).ty);}}
 for(int z=v.b;z;z=node(z).next){role[node(z).a]=role[node(z).b]=-j;put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Is:put(v.a,Peek);put(v.b,PatUse,v.a);
 if(fresh(v.a)){
 parts(v.b,node(v.a).ty,true);
 if(linear(node(v.a).ty)&&(node(v.b).op==PatTuple||node(v.b).op==PatStruct))fail(17,v.pos);
 // Save the miss after evaluating the subject and before declaring the bindings.
 int p=role[j];if(p>0&&(node(p).op==If||node(p).op==While)){role[v.a]=p;role[j]=0;}}
 break;
 case LetPat:put(v.a,PatUse,j);put(v.b,node(v.a).op==PatWild?Unused:linear(node(v.b).ty)&&!onlyShown(v.b)?Force:Peek,j);if(mode(v.b)==Force||fresh(v.b))parts(v.a,node(v.b).ty,v.c!=0);if(v.c)role[v.b]=j;break;
 case ForIn:put(v.a,PatUse,j);put(v.c,Unused);role[v.b]=j;break;
 case PatTuple:
 if(node(about).op==Tuple&&mode(about)!=Strict){
 for(int z=v.a,q=node(about).a;z&&q;z=node(z).next,q=node(q).next){
 put(z,PatUse,q);
 if(node(q).op==Tuple&&node(z).op==PatBind)put(q,Strict);}
 break;}
 case PatVariant:case PatOr:case PatStruct:case PatField:
 for(int z=v.a;z;z=node(z).next){put(z,PatUse,about);role[z]=-j;} // see viewPart()
 break;
 case Let:{
 // A branch can return a local whose lifetime ends before this let.
 // Its linear obligation passes to the new local when the arm exits.
 Node value=node(v.a);
 bool branch=value.op==Match||value.op==If||value.op==Block;
 put(v.a,branch&&linear(value.ty)?Soft:BindUse,j);break;}
 case Assign:put(v.a,node(v.a).op==Range?BindUse:Soft,j);break;
 case Set:
 for(int z=v.a;step(node(z).op)||node(z).op==Var;z=node(z).a){put(z,SubUse);if(node(z).op==Index&&!types.isArray(base(node(node(z).a).ty)))changed(v.a);}
 role[v.b]=-j;put(v.b,Strict);break;
 case Return:put(v.a,Yield);break;
 case Break:{
 // The value is that of the loop, so it is used as the loop is.
 int to=v.a?loopAround(j):0,about=to?aux(to):0,m=Soft;
 if(to&&mode(to)==Yield)m=Yield;
 else if(to&&mode(to)==BindUse&&node(about).op==Let&&node(about).c)m=types.isSlice(node(v.a).ty)||annotated(node(about).c-1)?BindUse:Blend;
 put(v.a,m,m==Soft?0:about);break;}
 case Continue:for(int z=v.a;z;z=node(z).next)put(z,Soft);break;
 case RaceOk:for(int z=v.a;z;z=node(z).next)put(z,Soft,j);break;
 case TaskTimeout:put(v.a,Strict); // duration precedes the lexical frame
 case TaskScope:scoped=true;put(v.b,m,about);break;
 case Provide:put(v.b,m,about);break;
 case Typed:role[v.a]=-j;put(v.a,m,about);break;
 case Default:role[v.a]=j;role[v.b]=-j;put(v.b,m,about);put(v.a,m==Blend||m==Taken||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Propagate:put(v.a,m==Blend||m==Taken||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Try:
 role[v.a]=j;if(v.c||node(v.a).op==Block)open(v.a,TryFrame);put(v.a,m,about);
 for(int z=v.b;z;z=node(z).next){put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Fail:case Repeat:put(v.a,Strict);break;
 case Defer:open(v.a,BodyFrame);break;
 case Contract:put(v.b,Yield);break;
 case Rule:if(v.b)open(v.b,BodyFrame);break;
 case Build:for(int z=v.a;z;z=node(z).next){role[node(z).a]=-j;put(z,FieldUse);put(node(z).a,Strict);}break;
 case Variant:if(v.b==2){for(int z=v.a;z;z=node(z).next){role[node(z).a]=-j;put(z,FieldUse);put(node(z).a,Strict);}break;}
 case Vector:case Tuple:for(int z=v.a;z;z=node(z).next){role[z]=-j;put(z,m!=SubUse||(node(z).op==Tuple&&mode(z)==Strict)?Strict:node(z).op==Tuple?SubUse:Peek);}break;
 case Gather:put(v.a,Unused);break;
 case Grow:role[v.a]=-j;put(v.a,Keep);break; // as if given to push
 case Move:role[v.a]=-j;put(v.a,m==Strict||m==Keep?m:Force);break;
 case Mut:hasMut=true;put(v.a,Lend);changed(v.a);break;
 case While:role[v.a]=j;open(v.a,LoopFrame);put(v.b,Unused);break;
 case For:role[v.b]=j;put(v.c,Unused);break;
 case ForElse:role[v.a]=j;put(v.a,Unused);put(v.b,m==Unused?Unused:Soft);break;
 case Loop:open(v.b,LoopFrame);break;
 case TaskFork:case Closure:closures=true;open(v.b,BodyFrame);put(v.b,Soft,j);break;
 case And:case Or:role[v.a]=j;break;
 case Show:role[v.a]=-j;borrowed(v.a);break;
 case CallOf:indirect(v.b,-v.c);break;
 case Call:{
 int dest=callee(v);if(v.b>0&&mode(v.b)==ReadUse)role[v.b]=-j;
 if(dest<0){for(int z=v.a;z;z=node(z).next)role[z]=-j;
 if(v.c<0)indirect(v.a,-v.c);
 break;}
 Decl&f=d[dest];int q=0;
 if(int z=receiver(v)){if(!(f.moves&1)&&node(z).op!=Var)borrowed(z,lentTo(f,0));put(z,f.moves&1?Keep:f.muts&1?Lend:ReadUse);if(f.muts&1)changed(z);q=1;}
 for(int z=v.a;z;z=node(z).next,q++){role[z]=-j;if(f.tag==Enum)put(z,Strict);
 else if(f.moves>>q&1){
 if(node(z).op==Member&&root(z)<0)borrowed(z);
 put(z,Keep);}
 else if(node(z).op!=Var)borrowed(z,lentTo(f,q));}
 break;}
 case Member:if(m==FieldUse)break;
 // The length of an array is part of its type, so this reads nothing.
 if(!(v.c&~Viewed)&&types.isArray(node(v.a).ty)&&root(j)>=0){
 put(j,FieldUse);for(int z=v.a;step(node(z).op)||node(z).op==Var;z=node(z).a)put(z,SubUse);break;}
 case Index:case Range:
 if(m!=SubUse&&root(j)>=0)for(int z=v.a;z&&(step(node(z).op)||node(z).op==Var);z=node(z).a)put(z,SubUse);
 break;
 }}}
 D bool isPlace(int j){
 int op=node(j).op,m=mode(j);
 return (op==Var||step(op))&&m!=SubUse&&m!=FieldUse&&root(j)>=0;}
 // Whether the type written for a local names a view.
 D __noinline__ bool annotated(int id){
 if(id<self->count)return self->views>>id&1;
 int q=h->locals[id].name;if(q<0||k(q+1)!=':')return false;
 for(q+=2;k(q)&&k(q)!='='&&k(q)!='|';q++)if(eq(q,W("view")))return true;
 return false;}
 // A value of this type may own some parts and show others. Moving it moves what it shows.
 D bool carrier(int ty){
 int kind=types.kind(ty);
 return kind==OptionOf||kind==ResultOf||kind==TupleOf||holds(*this,ty,true);}
 // What becomes of a view stored in the value around j.
 // viewed: the slot was written as a view. mixed: other parts of that value may own things.
 // at: the node whose mode decides, or 0 when the slot owns what it holds.
 struct Fate{int at,holder,creator;bool viewed,mixed,joint,moved;};
 // Whether j is the value of a closure or worker, not by return.
 D bool given(int j){return mode(j)==Soft&&aux(j)&&(node(aux(j)).op==Closure||node(aux(j)).op==TaskFork);}
 // Whether local id ends with closure c. What an argument shows is for callbacks() to say.
 D bool within(int id,int c){
 int x=h->locals[id].name;if(x<node(c).pos)return false;
 for(int z=node(c).op==TaskFork?0:node(c).a;z;z=node(z).next)if(node(z).pos==x)return node(z).b==2&&owning(id);
 return owning(id);}
 // Whether what closure c returns in place j, or around j, shows a local of its own. c=0: the innermost closure
 // around j, and true if there is none.
 D __noinline__ bool lost(int j,int c,bool direct){
 if(!c){c=j;while(c<=h->nn&&(node(c).op!=Closure||first(node(c).b)>j))c++;if(c>h->nn)return true;}
 int from=root(j);if(direct&&within(from,c))return true;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)if(items[q].flags&HardView&&within(root(items[q].place),c))return true;
 return false;}
 // The slot of a parameter that a value goes to through tuples and the like: the first of the n steps is the
 // innermost, each the number of a part. at: the text of the parameter's type. The text of the slot, or 0.
 D int slotText(int at,const signed char*steps,int n){
 while(at&&n&&!eq(at,"view")){
 int part=steps[--n];if(part<0)return 0;
 if(k(at)=='('||k(at)=='[')at++;
 else{
 while(k(at)=='a'&&k(at+1)=='.'&&k(at+2)=='a')at+=2;
 if(k(at)!='a'||k(at+1)!='<')return 0;
 at+=2;}
 while(at&&part--)at=afterComma(at);}
 return at;}
 D __noinline__ Fate fate(int j){
 Fate o{0,-1,0,false,false,false,false};int from=0; // the part of j that was looked at before
 signed char steps[8];int deep=0;
 auto inside=[&](int part){if(deep<8)steps[deep]=part<127?part:-1;deep++;};
 for(int n=0;n<64;n++){
 int m=mode(j),up=role[j];if(up<0)up=-up;
 if(up&&node(up).op==Move){o.moved=true;from=j;j=up;continue;}
 if(m==Yield){o.at=j;o.viewed|=self->views>>ViewNamed&1;return o;}
 if(given(j)){o.at=j;return o;}
 if((m==BindUse||m==Soft)&&aux(j)&&(node(aux(j)).op==Let||node(aux(j)).op==Assign)){
 o.holder=node(aux(j)).c-1;if(o.holder<0)return o;
 o.at=j;o.creator=aux(j);o.viewed|=annotated(o.holder);return o;}
 // `let (a, b) = (x[..], y)`: each name holds its part. In a branch it holds one of several.
 if(m==Peek&&n&&node(j).op==Tuple&&node(aux(j)).op==LetPat&&node(node(aux(j)).a).op==PatTuple){
 int z=node(node(aux(j)).a).a;for(int q=node(j).a;q&&q!=from&&z;q=node(q).next)z=node(z).next;
 if(!z||(node(z).op!=PatBind&&node(z).op!=PatWild))return o;
 if(node(z).op==PatBind&&node(z).b){o.holder=node(z).b-1;o.viewed|=annotated(o.holder);}
 o.at=j;o.creator=aux(j);o.joint|=node(aux(j)).b!=j;return o;}
 if(!up)return o;
 Node&v=node(up);int dest=callee(v);
 if(m==ReadUse&&((v.op==CallOf&&j!=v.a)||(v.op==Call&&dest<0&&!v.b))){o.at=j;return o;} // lent for the call
 if(v.op==Call&&(dest<0||d[dest].tag!=Enum)){
 if((m!=ReadUse&&m!=Keep)||dest<0)return o;
 int q=receiver(v)?1:0;for(int z=v.a;z&&z!=j;z=node(z).next)q++;
 o.at=j;o.viewed|=q<d[dest].count&&(d[dest].views>>q&1);
 // Beside an owned part only the text tells whether this one is for a view.
 if(o.mixed&&o.viewed&&deep<=8)if(int at=slotText(lentTo(d[dest],q),steps,deep)){o.viewed=eq(at,"view");o.mixed=!o.viewed;}
 // A container of views keeps what it is given.
 int to=v.a;if(receiver(v))to=receiver(v);to=strip(to);
 if(m==Keep&&q&&d[dest].muts&1&&(node(to).op==Var||step(node(to).op))&&root(to)>=self->count&&annotated(root(to))){o.viewed=true;o.holder=root(to);o.creator=up;}
 return o;}
 if(m==ReadUse&&(v.op==If||v.op==Block||v.op==Match)){from=j;j=up;continue;}
 if(m!=Strict)return o;
 int ty=v.op==Set?node(node(v.a).a).ty:v.ty;
 if(types.kind(ty)==Instance)ty=types.a(ty);
 Decl*s=ty>=Named&&ty<Open?&d[ty-Named]:nullptr;
 switch(v.op){
 case Set:{
 // Only a field of a local, which cannot outlive what it shows.
 int id=root(v.a);
 if(node(v.a).op==Index&&node(node(v.a).a).op==Var&&id>=self->count&&types.isArray(base(ty))){o.at=j;o.holder=id;o.creator=up;return o;}
 if(node(v.a).op!=Member||id<self->count||!s||s->tag!=Struct)return o;
 int q=(node(v.a).c&~Viewed)-1;
 o.at=j;o.holder=id;o.creator=up;o.viewed|=q>=0&&viewField(*s,q);return o;}
 case Build:{
 int z=v.a;while(z&&node(z).a!=j)z=node(z).next;inside(-1);
 if(int q=s&&z?memberOf(*this,*s,node(z).pos):-1;q>=0)o.viewed|=viewField(*s,q);
 break;}
 case Call:inside(-1);o.viewed|=d[dest].views!=0;break;
 case Variant:inside(types.kind(ty)==OptionOf?0:types.kind(ty)==ResultOf?eq(v.pos,"Err"):-1);if(s)o.viewed|=s->views!=0;else o.mixed|=types.kind(ty)!=OptionOf;break;
 case Tuple:{int part=0;for(int z=v.a;z&&z!=j;z=node(z).next)part++;inside(part);o.mixed=true;break;}
 case If:case Match:case Default:o.joint=true;break;
 case Vector:inside(0);break;
 case Block:case Typed:break;
 default:return o;}
 from=j;j=up;}
 return o;}
 // Whether a view of this local shows something that ends with the function. A local that is
 // a view, or can be copied, owns nothing. An array does: it lies in the frame.
 D bool dying(int id){return !h->scope[id]&&!kept(id)&&owning(id);}
 D __noinline__ bool owning(int id){return !types.isSlice(h->locals[id].ty)&&(types.isArray(h->locals[id].ty)||!plain(h->locals[id].ty))&&!annotated(id);}
 // Pass 2, for a place stored in a value. True when it is only shown there.
 D __noinline__ bool stored(int j){
 int ty=node(j).ty,from=root(j);bool slice=types.isSlice(ty),held=false,view=node(j).op==Range||node(j).c&Viewed;
 if(plain(ty)&&!view)return false;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)held|=items[q].flags&HardView;
 if(!slice&&!view&&!held){
 // Most often an owner goes to a function that takes no views. Then nothing needs to be followed.
 Node&up=node(role[j]<0?-role[j]:0);int dest=callee(up);
 if(up.op==Move||(dest>=0&&d[dest].tag!=Enum&&!(d[dest].views&~(7ull<<ViewHeld))&&!(d[dest].muts&1)))return false;}
 Fate o=fate(j);
 // An owner in a slot for a view is shown, not moved.
 if(!o.at||(!slice&&!o.viewed)||(!slice&&!view&&!held&&(o.mixed||o.moved)))return false;
 int m=mode(o.at);bool direct=view||(!slice&&!held);
 // What such a name or an array shows must live as long as it does.
 if(o.holder>=0&&(mode(j)==Soft||(node(o.creator).op==Set&&node(node(o.creator).a).op==Index))){
 auto younger=[&](int id){return id>=self->count&&owning(id)&&h->locals[id].name>h->locals[o.holder].name;};
 if(direct&&younger(from))return false;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)if(younger(root(items[q].place)))return false;}
 if(m==Yield){
 bool local=direct&&dying(from);
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&dying(root(items[q].place));
 if(local&&lost(j,0,direct))fail(14,node(j).pos);
 }else if(m==Soft&&o.holder<0){if(lost(j,aux(o.at),direct))fail(14,node(j).pos);}
 else if(o.holder>=0)lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0),direct);
 put(j,ReadUse);return true;}
 // Whether a move parameter gets place j without the word `move`. The place may be the last value of a branch.
 D __noinline__ bool unmoved(int j){
 for(int n=0;n<200;n++){
 j=abs(role[j]);int op=node(j).op;
 if(!j||op==Move)return false;
 if(op==Call||op==Grow)return true;}
 return false;}
 // Whether j, a parameter or field written `view str`, is all that the function ends with. Blood gives that out as
 // a str, but not behind `return` or in a branch. Text never changes, so both may name the same bytes.
 D __noinline__ bool handsOut(int j){
 if(tail(h->root)!=j)return false;
 Node&v=node(j);if(v.op==Var)return root(j)<self->count&&annotated(root(j));
 int decl=v.op==Member?node(v.a).ty:0;if(types.kind(decl)==Instance)decl=types.a(decl);decl-=Named;
 int q=(v.c&~Viewed)-1;
 return decl>=0&&decl<Open-Named&&d[decl].tag==Struct&&q>=0&&q<d[decl].count&&viewField(d[decl],q);}
 // Pass 2, for a place whose value is taken over by something else.
 D void take(int j,int m){
 int ty=node(j).ty,x=node(j).pos;Place p=place(j);
 bool view=node(j).op==Range||node(j).c&Viewed&&node(j).op!=Call||(m==Yield&&self->views>>ViewResult);
 if(view||types.isSlice(ty)){
 // A view may be returned when everything it shows belongs to the caller.
 bool local=view&&dying(p.root);
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&dying(root(items[q].place));
 if(given(j)?lost(j,aux(j),view):m==Yield?local&&lost(j,0,view):view)fail(14,x);
 return;}
 // Most places show nothing and have no item at all.
 const int first=h->scope[p.root]-1;bool carries=false;
 if(first>=0){
 bool shows=false;for(int q=first;q>=0;q=items[q].next)shows|=items[q].flags&HardView;
 carries=shows&&m!=Yield&&carrier(ty);
 Fate o{0,-1,0,false,false,false,false};if(carries){o=fate(j);carries=o.at!=0;}
 bool leaves=m==Yield||(carries&&mode(o.at)==Yield);
 if(carries&&o.holder>=0)lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0),false);
 // Returning a numeric or boolean field copies the scalar, even if its
 // record was borrowed. Explicit view results were checked above.
 if(leaves&&shows&&node(j).op==Member&&(number(ty)||ty==Bool))return;
 if(leaves&&shows)for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)if(items[q].flags&HardView&&dying(root(items[q].place))){fail(14,x);return;}}
 if(m!=Force&&(copies(ty)||(ty>=Named&&(m==Soft||m==Yield)&&plain(ty))))return; // below Named both ask the same
 if(p.index&&m==Strict&&plain(ty))return;
 if(p.index){fail(14,x);return;}
 if(p.n)for(int q=node(j).a;q&&(step(node(q).op)||node(q).op==Var);q=node(q).a)if(linear(node(q).ty)){fail(14,x);return;}
 int ref=h->locals[p.root].ref;
 if(ref==EachFresh){fail(14,x);return;}
 if(m==Yield&&ty==Str&&handsOut(j))return;
 if(readOnly(p.root)||(ref==Each&&m==Keep&&unmoved(j))){fail(12,x);return;}
 if(m==Yield&&p.root<self->count&&self->muts>>p.root&1){fail(14,x);return;}
 if(first>=0)for(int q=h->scope[p.root]-1;q>=0;q=items[q].next){
 Item&i=items[q];int from=root(i.place);
 if(i.flags&HardView&&(carries||ref==ScopedTask))continue;
 if(i.flags&HardView){if(m!=Yield||dying(from))fail(14,x);}
 else if(readOnly(from))fail(12,x);
 else if(from<self->count&&self->muts>>from&1)fail(14,x);
 else if(i.flags&ElementView||place(i.place).index)fail(14,x);}
 // Nothing can go wrong after the last use. A mut parameter must be whole again at the end.
 if(until&&until[p.root]>0&&!(p.root<self->count&&self->muts>>p.root&1)){
 int at=j;while(step(node(at).op))at=node(at).a;
 if(until[p.root]==at)return;}
 // The same place is usually moved in sibling branches.
 for(int q=n-1;q>=0&&q>=n-8;q--)if(items[q].holder==Moved){
 Place o=place(items[q].place);if(o.root==p.root&&o.n==p.n&&covers(o,p))return;}
 add(Moved,j,0,0);}
 // Whether the name at j, in a pattern for the result of call at, stands for a part that is declared as a view.
 D __noinline__ bool viewPart(int j,int at){
 int c=callee(node(at)),up=-role[j],part=j;if(c<0||up<=0||!(d[c].views>>ViewHeld))return false;
 if(node(up).op==PatField){part=up;up=-role[up];}
 if(up<=0||node(up).op==PatTuple||node(up).op==PatOr||(role[up]<0&&node(-role[up]).op>=PatBind&&node(-role[up]).op<=PatField))return false; // only the outermost pattern
 int kind=types.kind(node(at).ty);
 if(kind==OptionOf||kind==ResultOf)return d[c].views>>ViewNamed&1;
 return viewIn(part,up,node(at).ty,false);}
 // Whether the part of pattern up that a name is for is declared with a view. all: on everything the part can own.
 D __noinline__ bool viewIn(int part,int up,int ty,bool all){
 Args here{ty,0,nullptr};if(types.kind(ty)==Instance)ty=types.a(ty);
 if(ty<Named||ty>=Open)return false;
 Decl&s=d[ty-Named];Node&v=node(up);bool variant=v.op==PatVariant,named=node(part).op==PatField;int start=0,n=s.count;
 if(variant){
 int tag=0;while(tag<s.count&&!same(v.pos,s.fields[tag]))tag++;
 if(tag==s.count)return false;
 start=s.types[tag];n=s.width(tag);}
 int q=0;if(named)while(q<n&&!same(node(part).pos,variant?s.labels[start+q]:s.fields[q]))q++;
 else for(int z=v.a;z&&z!=part;z=node(z).next)q++;
 if(q>=n)return false;
 if(!all)return variant?s.views>>min(start+q,63)&1:viewField(s,q);
 for(int k=0;k<s.generics;k++)if(linear(typeArgument(here.ty,k)))here.mask|=1u<<k;
 return lentSlot(s,variant?start+q:q,variant,&here);}
 // Whether name j of a pattern only shows a linear value, as the field or payload it stands for is a view.
 D __noinline__ bool viewName(int j){
 int part=j,up=-role[j];if(up<=0)return false;
 if(node(up).op==PatField){part=up;up=-role[up];}
 int op=up>0?node(up).op:0;
 return (op==PatStruct||op==PatVariant)&&node(up).ty>=Named&&viewIn(part,up,node(up).ty,true);}
 D void bindPattern(int j,int id){
 int about=aux(j),at=about,creator=j;
 if(node(at).op==LetPat||node(at).op==ForIn){creator=node(at).op==LetPat?at:node(at).b;at=node(at).b;}
 int flags=node(about).op==ForIn?ElementView:0;
 bool taken=node(at).op==Move||mode(at)==Force;if(flags&&node(at).op==Mut)flags|=Lent;at=strip(at);
 while(node(at).op==Propagate||node(at).op==Default)at=strip(node(at).a);
 // A let-else binding is created only after the failing branch has left.
 if(root(at)<0&&viewPart(j,at)){shown(node(at),id,creator);return;}
 if(taken||root(at)<0){if(linear(h->locals[id].ty)){
 if(!viewName(j))add(Owed,j,node(about).op==LetPat?about:j,0);
 else if(root(at)>=0)lend(id,at,creator,HardView,false);} // what the whole value showed
 return;}
 if(root(at)==id)return;
 if(int ty=h->locals[id].ty;plain(ty)){if(h->scope[root(at)]&&holds(*this,ty,true))lend(id,at,creator,HardView,false);return;}
 lend(id,at,creator,flags);}
 // Whether a loop over a list or array of type ty gives copies of its elements.
 D __noinline__ bool givesCopies(int ty){int e=types.elem(ty);if(!e)e=vecElement(*this,ty);return e&&copies(e);}
 // One argument must be the only way to reach a place that the call changes or keeps.
 D void aliases(int j){
 Node v=node(j);Decl&f=d[callee(v)];
 int recv=receiver(v),q=0;bool isOp=f.tag==Sig;
 for(int z=recv?recv:v.a,isRecv=recv!=0;z;z=isRecv?(isRecv=0,v.a):node(z).next,q++){
 bool changes=isRecv?(f.muts&1):(node(z).op==Mut);
 bool keeps=(f.tag==Fn||isOp)&&(f.moves>>q&1);
 if(!changes&&!keeps)continue;
 int at=strip(z);if(root(at)<0||(keeps&&!changes&&copies(node(at).ty)))continue;
 for(int o=recv?recv:v.a,oRecv=recv!=0;o;o=oRecv?(oRecv=0,v.a):node(o).next){
 if(o==z||(!changes&&!isRecv&&!oRecv&&o>z))continue;
 bool method=isRecv&&!isOp&&!keeps&&node(o).op!=Mut; // what it cannot tell apart is let through, as before
 int other=strip(o);
 if(!(node(other).op==Var||step(node(other).op))||root(other)<0){mixed|=changes&&(!isRecv||isOp||f.moves&1);continue;} // as in lends()
 if(root(other)!=root(at))continue;
 if(method&&(f.intrinsic||f.tag!=Fn))continue;
 bool oMut=oRecv?(f.muts&1):(node(o).op==Mut);
 if(!oMut&&(changes?copy(o):plain(node(other).ty)&&node(other).ty<Named))continue;
 Place p=place(at),seen=place(other);if(!overlap(p,seen)||(changes&&!oMut&&spares(j,z,p,seen,o)))continue;
 if(!method||f.tag==Fn&&shows(node(other).ty))fail(changes?15:11,oRecv?node(z).pos:node(o).pos);}}}
 // The same for an argument that is no place but may show one. A function value has no declaration, but
 // `mut` stands at the call. A pass of its own, for only few functions have such a call: see mixed.
 D __noinline__ void crossed(){
 for(int j=1;j<=h->nn;j++)if(node(j).op==Call||node(j).op==CallOf)for(int z=argument(j,0);z;z=argument(j,z))if(node(z).op==Closure||lends(j,z))
 for(int o=argument(j,0);o;o=argument(j,o))if(o!=z){
 giver=j;lending=z;
 if(node(z).op!=Closure&&separate(o,strip(z)))continue;
 // A block that ends in a place is that place, also when what it holds are plain values.
 if(int y=chosen(strip(o)),to=strip(z);node(z).op!=Closure&&y!=strip(o)&&(node(y).op==Var||step(node(y).op))&&root(y)>=0&&!view(y)&&
    plain(node(o).ty)&&node(o).ty>=Named&&!copies(node(o).ty)&&meet(y,to)){
 giver=j;lending=z;
 if(!spares(j,z,place(to),place(y)))fail(15,node(y).pos);}
 if(node(z).op==Closure||root(strip(o))<0)handed(o,node(z).op==Closure?-z:strip(z));
 else if(callee(node(j))<0&&!copy(o)&&meet(strip(o),strip(z)))fail(15,node(strip(o)).pos);}} // else see aliases()
 // Whether argument o is a choice whose value is a copy, so that the call may change the place changed: a
 // choice of plain values always, any other when an arm lies elsewhere. See Lower::markArms.
 D __noinline__ bool separate(int o,int changed){
 int part[32],n=0,ty=node(o).ty;part[n++]=chosen(o);
 int op=node(part[0]).op,all=node(part[0]).ty;if(op!=If&&op!=Match&&op!=Default)return false;
 if(all!=ty&&(linear(all)||holds(*this,all,true)||holds(*this,all,false)))return false;
 if(linear(ty)||types.isSlice(ty)||holds(*this,ty,true)||holds(*this,ty,false))return false;
 bool value=plain(ty),apart=value;
 for(int i=0;i<n;i++){
 int q=part[i];op=node(q).op;
 if(n>28)return false;
 if(op==If){part[n++]=tail(node(q).b);part[n++]=tail(node(q).c);}
 else if(op==Default){part[n++]=tail(node(q).a);part[n++]=tail(node(q).b);}
 else if(op==Match){for(int z=node(q).b;z;z=node(z).next){if(n>28)return false;part[n++]=tail(node(z).a);}}
 else if(!q||op==Return||op==Break||op==Continue||op==Fail){if(!value)return false;} // beside it nothing is copied
 else if((op==Var||step(op))&&!view(q)&&root(q)>=0)apart|=!meet(q,changed);
 else apart=true;}
 if(apart)for(int i=0;i<n;i++){ // what an arm builds may still show the place
 int q=part[i];op=node(q).op;
 if(q&&op!=If&&op!=Match&&op!=Default&&!((op==Var||step(op))&&!view(q)&&root(q)>=0))handed(q,changed);}
 return apart;}
 // Whether closure z changes the local under place j, one of the function around it, whatever field.
 D __noinline__ bool changedIn(int z,int j){
 int id=root(j);return id>=0&&h->locals[id].name<node(z).pos&&alters(id,first(node(z).b),z);}
 // Whether a node from low to before end changes local id.
 D __noinline__ bool alters(int id,int low,int end){
 for(int q=low;q<end;q++)if(node(q).op==Assign?node(q).c-1==id:node(q).op==Set?root(node(q).a)==id:isPlace(q)&&root(q)==id&&(mode(q)==Lend||mode(q)==Force||((mode(q)==Strict||mode(q)==Keep)&&!copies(node(q).ty))))return true;
 return false;}
 // An element of an array is passed as a view, unless it is a number. What lies in a Vec is copied. A range is
 // a view of either, see elements().
 D __noinline__ bool element(int z){
 int ty=node(z).ty;bool in=false;
 if(ty<Named&&ty!=Str&&!param(ty))return false;
 for(;step(node(z).op);z=node(z).a){
 if(node(z).op==Range)return false;
 if(node(z).op==Index){if(!types.isArray(base(node(node(z).a).ty)))return false;in=true;}}
 return in&&root(z)>=0;}
 // A block of nothing but a value is that value.
 D int bare(int z){while(node(z).op==Block&&node(z).a&&!node(node(z).a).next)z=node(z).a;return z;}
 D int tail(int z){while(node(z).op==Block&&node(z).a){z=node(z).a;while(node(z).next)z=node(z).next;}return z;}
 // The same through the fields of what is no place: in `(if c { s } else { t }).v` the if.
 D int chosen(int z){for(z=tail(z);node(z).op==Member&&root(z)<0;z=tail(node(z).a));return z;}
 // The place that a block ends with, or that every branch of an if or match ends with. It is passed as a
 // view too, unless it can be copied. 0 when the branches differ: then the argument is a value of its own.
 // A choice of plain values is one even when they do not, see elements().
 D __noinline__ int branched(int z){
 int op=node(z).op,at=0;if(op!=Block&&op!=If&&op!=Match)return 0;
 z=tail(z);op=node(z).op;
 if(op==If){at=tail(node(z).b);if(!matches(at,tail(node(z).c)))return 0;}
 else if(op==Match){for(int q=node(z).b;q;q=node(q).next){int x=tail(node(q).a);if(at&&!matches(at,x))return 0;at=x;}}
 else at=z;
 return at&&(node(at).op==Var||(step(node(at).op)&&node(at).op!=Range))&&root(at)>=0&&node(at).ty>=Named&&!copies(node(at).ty)?at:0;}
 // Whether two nodes name the same place, without an index.
 D bool matches(int a,int b){
 if(!a||!b||!(node(a).op==Var||step(node(a).op))||!(node(b).op==Var||step(node(b).op))||root(a)<0||root(a)!=root(b))return false;
 Place p=place(a),q=place(b);return p.n==q.n&&!p.index&&!q.index&&covers(p,q);}
 // Such arguments of call j are followed when a later argument changes their local before the call runs.
 // Beside an argument `mut s` itself an element of s is copied.
 D __noinline__ void elements(int j){
 const int recv=node(j).op==Call&&node(j).b>0?node(j).b:0,list=node(j).op==Call?node(j).a:node(j).b;
 for(int z=recv?recv:list,next;z&&(next=z==recv?list:node(z).next);z=next)
 if(node(z).op!=Var&&!inert(node(z).op))if(int y=bare(z),op=node(y).op,at=step(op)?element(y)||(op==Range&&root(y)>=0)?y:chosenPlace(y):(op!=Block&&op!=If&&op!=Match)||valued(y)?0:branched(y);at&&mode(at)==ReadUse)
 for(int q=next;q;q=argument(j,q))if(alters(root(at),first(q),node(q).op==Mut?strip(q):q+1)){add(Passed,at,j,HardView);break;}}
 // The place that y, a field of a choice or of a block, is a part of, or 0 when it is a value of its own.
 D __noinline__ int chosenPlace(int y){
 if(node(y).op!=Member||root(y)>=0)return 0;
 int z=chosen(y),op=node(z).op;
 if(op==If||op==Match)return bits(node(y).ty)?0:branched(z);
 return (op==Var||(step(op)&&op!=Range))&&root(z)>=0&&node(y).ty>=Named&&!copies(node(y).ty)?z:0;}
 // Whether argument z is an if or match that gives a plain value. Every branch then gives a copy.
 D __noinline__ bool valued(int z){z=tail(z);int op=node(z).op;return (op==If||op==Match)&&bits(node(z).ty);}
 // A plain value that holds neither a function nor a view. Only such a one is duplicated, see isolateRead().
 D __noinline__ bool bits(int ty){return plain(ty)&&!linear(ty)&&!holds(*this,ty,false)&&!holds(*this,ty,true);}
 // Whether place j is what changed stands for in handed(). One function for both: it saves registers.
 D __noinline__ bool hit(int j,int changed){return changed<0?changedIn(-changed,j):node(j).op==Var?root(j)==root(changed):meet(j,changed);}
 D bool view(int j){return node(j).op==Range||(node(j).op!=Call&&node(j).c&Viewed);}
 // Whether a call gets a copy of the place in argument o: of a number, and of what is read through an
 // index, can be copied and holds no view.
 D __noinline__ bool copy(int o){
 int at=strip(o),ty=node(at).ty;if(node(o).op==Mut||view(at))return false; // an array shown as a slice is no copy
 if(ty<Named)return plain(ty);
 while(node(at).op==Member)at=node(at).a;
 return step(node(at).op)&&copies(ty)&&!holds(*this,ty,true);}
 // The argument of call j after z, a receiver first. 0 asks for the first and ends the list.
 D int argument(int j,int z){
 Node&v=node(j);int recv=v.op==Call&&v.b>0?v.b:0,list=v.op==Call?v.a:v.b;
 return !z?recv?recv:list:z==recv?list:node(z).next;}
 // Whether call j may change the place in its argument z. As in aliases(), a method that changes its
 // receiver may be given views of it.
 D __noinline__ bool lends(int j,int z){
 Node&v=node(j);int c=v.op==Call?callee(v):-1;
 return root(strip(z))>=0&&(node(z).op==Mut||(c>=0&&receiver(v)==z&&d[c].muts&1&&(d[c].tag==Sig||d[c].moves&1)));}
 // What to find out about a mut parameter: whether its part, n fields deep, is written.
 struct Ask{int decl,param,n,part[6];};
 // The path of place j below parameter param, from the outside in, or -1 when j lies elsewhere. It is cut
 // where part is full and at a union, whose fields are one.
 D __noinline__ int path(int j,int param,int*part){
 auto kind=[&](int q){return node(q).op&~Handed;};
 auto skip=[&](int q){int op=kind(q);return op==Mut||op==Move||(op==Member&&!(node(q).c&~Viewed));};
 int deep=0,cut=6;
 for(int q=j;;q=node(q).a){
 if(skip(q))continue;
 if(!step(kind(q))){if(kind(q)!=Var||node(q).b-1!=param)return -1;break;}
 deep++;}
 int at=deep;
 for(int q=j;kind(q)!=Var;q=node(q).a){
 if(skip(q))continue;
 bool field=kind(q)==Member;if(--at<6)part[at]=field?node(q).c&~Viewed:-1;
 if(field){
 int ty=node(node(q).a).ty;if(types.kind(ty)==Instance)ty=types.a(ty);
 if(ty>=Named&&ty<Open&&d[ty-Named].flags&CustomLayout&&!(d[ty-Named].flags&(LikeC|Bare)))cut=at;}}
 return min(deep,cut);}
 // Whether two steps of a path may meet. An element of a library type lies in any of its fields.
 D bool meets(int a,int b){return a==b||a<0||b<0;}
 // Whether j is a place in parameter w.param that overlaps the part asked for. If so, rest is what is left of
 // that part below j.
 D __noinline__ bool touches(int j,const Ask&w,Ask&rest){
 int part[6],deep=path(j,w.param,part);if(deep<0)return false;
 for(int q=0;q<min(deep,w.n);q++)if(!meets(part[q],w.part[q]))return false;
 rest.n=0;for(int q=deep;q<w.n;q++)rest.part[rest.n++]=w.part[q];
 return true;}
 // Whether one of the first n asked parts is written, directly or through a call. Blood goes by what stands in
 // the body, run or not. Each pair of a parameter and a part is looked at once, so recursion ends. What can not be told counts as
 // written: a body of the library behind a whole argument (it may write memory by address), a function
 // value, an operation of a trait and a service. Nobody can write through a result.
 D __noinline__ bool writes(Ask*list,int n,int room){
 Function*mine=h;bool yes=false;
 auto ask=[&](int c,int param,Ask&a){
 if(c<0){yes=true;return;}
 a.decl=c;a.param=param;
 for(int q=0;q<n;q++){
 Ask&o=list[q];bool same=o.decl==c&&o.param==param&&o.n==a.n;
 for(int z=0;z<a.n&&same;z++)same=o.part[z]==a.part[z];
 if(same)return;}
 if(n>=room)yes=true;else list[n++]=a;};
 for(int at=0;at<n&&!yes;at++){
 Ask w=list[at],rest;Decl&f=d[w.decl];h=Job::f+w.decl;
 if(f.tag!=Fn||f.intrinsic||!f.body||w.decl==r->entry||h->nn<=0||((!w.n||w.part[0]<0)&&(keeps()||w.decl<Job::base))||
 (walked+=h->nn)>1<<18){yes=true;break;}
 int open=0; // places behind a `mut` that no argument accounts for yet
 for(int j=1;j<=h->nn&&!yes;j++){
 Node v=node(j);v.op&=~Handed;
 switch(v.op){
 case Assign:yes=v.c-1==w.param;break;
 case Set:case Move:yes=touches(v.a,w,rest);break;
 case Mut:open+=touches(v.a,w,rest);break;
 case Call:case CallOf:{
 int c=callee(v),recv=v.op==Call?receiver(v):0,q=0;
 if(recv){
 bool named=(node(recv).op&~Handed)==Mut;
 if((named||d[c].muts&1)&&touches(recv,w,rest)){open-=named;ask(c,0,rest);}
 q=1;}
 for(int z=v.op==Call?v.a:v.b;z;z=node(z).next,q++)
 if((node(z).op&~Handed)==Mut&&touches(z,w,rest)){open--;ask(c,q,rest);}
 break;}}}
 yes|=open!=0;}
 h=mine;return yes;}
 // Which parameter argument z of call j is for, or -1. `T.f(x)` names a type before the dot.
 D int position(int j,int z){
 int recv=receiver(node(j)),q=recv?1:0;if(z==recv&&recv)return 0;
 for(int o=node(j).a;o;o=node(o).next,q++)if(o==z)return q;
 return -1;}
 // Lists what function c reads of its parameter param, as parts of the place lent, when seen is given for the
 // parameter. Handing it on, capturing it or taking it apart reads all of it. -1: no room.
 D __noinline__ int readParts(int c,int param,const Place&lent,const Place&seen,Ask*list,int room){
 Function*mine=h;h=Job::f+c;int n=0,to=list[0].param;
 if(d[c].intrinsic||!d[c].body||c==r->entry||h->nn<=0||(walked+=h->nn)>1<<18)n=-1;
 int inside=INT_MAX; // where the closure around j begins
 for(int j=h->nn;j>0&&n>=0;j--){
 int op=node(j).op&~Handed;if(j<inside)inside=INT_MAX;
 if(op==Closure)inside=min(inside,first(j));
 if(op!=Var||node(j).b-1!=param)continue;
 int top=j,part[6],whole[12],deep=0;
 // What a place is a step of comes soon after it. Missing that only makes the part larger.
 for(int q=j+1;q<=h->nn&&q<=top+64;q++)if(node(q).a==top&&step(node(q).op&~Handed))top=q;
 walked+=top-j+64;
 for(int q=0;q<seen.n;q++)whole[deep++]=seen.part[q];
 if(j<inside)for(int q=0,more=path(top,param,part);q<more;q++)whole[deep++]=part[q];
 bool apart=false;for(int q=0;q<min(deep,lent.n)&&!apart;q++)apart=!meets(whole[q],lent.part[q]);
 if(apart)continue;
 if(n>=room){n=-1;break;}
 Ask&a=list[n++];a={c,to,0,{}};for(int q=lent.n;q<deep&&a.n<6;q++)a.part[a.n++]=whole[q];}
 h=mine;return n;}
 // Space for a list of them: behind the last item, later behind the last frame.
 D Ask*asks(int&room){
 char*from=frames?(char*)(frames+top):(char*)(items+n),*to=frames?(char*)(frames+depth):(char*)(items+this->room);
 room=min(to-from,(long)(256*sizeof(Ask)))/(int)sizeof(Ask);return (Ask*)from;}
 // Whether call j leaves the place seen as it is, although its argument z lends the place lent, which overlaps it.
 // other: the argument that is seen, if it is that as a whole.
 D __noinline__ bool spares(int j,int z,const Place&lent,const Place&seen,int other=0){
 Node&v=node(j);int c=callee(v),q=position(j,z);
 if(c<0||d[c].tag!=Fn||q<0)return false;
 if(!exact){doubt=true;return false;}
 int room;Ask*list=asks(room);if(room<1)return false;
 list[0]={c,q,0,{}};
 if(int o=other?position(j,other):-1;o>=0&&!(d[c].moves>>o&1)){
 int ty=d[c].types[o];if(types.kind(ty)==Instance)ty=types.a(ty);
 if(ty>=Named&&ty<Open&&d[ty-Named].tag==Struct){
 int n=readParts(c,o,lent,seen,list,room);return n>=0&&(!n||!writes(list,n,room));}}
 for(int o=lent.n;o<seen.n;o++)list[0].part[list[0].n++]=seen.part[o];
 return !writes(list,1,room);}
 // A closure written as an argument of an @inline function becomes part of the caller, if that function calls it
 // at one place and not in a loop. What it moves is then moved in the caller. 2: it runs for sure, 1: perhaps.
 bool caught; // spliced() met a try block of the callee around the call of the closure
 D __noinline__ int spliced(int j){
 caught=false;
 int p=-role[j],c=p>0&&node(p).op==Call?callee(node(p)):-1,q=c>=0&&node(j).op==Closure?position(p,j):-1;
 if(q<0||d[c].tag!=Fn||!(d[c].flags&InlineHint))return 0;
 if(!exact){doubt=true;return 0;}
 Function*mine=h;h=Job::f+c;
 int how=!d[c].body||c==r->entry||h->nn<=0||(walked+=h->nn)>1<<18?0:2,at=0,calls=0,name=how?h->locals[q].name:0;
 for(int i=1;i<=h->nn&&how;i++){
 Node v=node(i);v.op&=~Handed;
 // `body(x)` names the parameter in the call itself.
 bool call=v.op==Call&&!v.b&&callee(v)<0&&same(v.pos,name);
 if(call||(v.op==Var&&v.b-1==q)){if(at)how=0;at=i;calls+=call;}
 else if(!at){if(v.op==Return||v.op==Fail||v.op==Break||v.op==Propagate)how=1;}
 else switch(v.op){
 case CallOf:calls+=v.a==at;break;
 case For:case ForIn:case While:case Loop:case Closure:case Rule:if(int from=body(v);from&&from<=at)how=0;break;
 case If:case Match:case And:case Or:case Default:case Defer:case Try:if(first(i)<=at){if(v.op==Defer||at>v.a)how=1;else if(v.op==Try)caught=true;}break;}}
 h=mine;return !at?min(how,1):calls?how:0;}
 // Whether node j lies in a closure of its own. What is changed there is changed for every view made outside.
 D __noinline__ bool enclosed(int j){
 if(!closures)return false;
 if((walked+=(h->nn-j)>>2)>1<<18)return true;
 for(int q=j+1;q<=h->nn;q++)if((node(q).op==Closure||node(q).op==TaskFork)&&first(q)<=j&&!spliced(q))return true;
 return false;}
 // Which of the items w a call leaves alone, when place j is lent to it.
 D __noinline__ U spared(int j,const Place&p,U w){
 int z=node(j+1).op==Mut&&node(j+1).a==j?j+1:j,call=-role[z];U out=0;
 if(call<=0||node(call).op!=Call||(exact&&enclosed(j)))return 0;
 for(;w;w&=w-1)if(spares(call,z,p,e[__ffsll(w)-1].place)){out|=w&-w;}else if(!exact)break;
 return out;}
 D void shown(const Node&call,int id,int creator){
 auto one=[&](int z,bool lent){
 z=bare(strip(z));if(int at=z?branched(z):0)z=at;
 if(!z||!(node(z).op==Var||step(node(z).op))||root(z)<0||(plain(node(z).ty)&&!types.isArray(node(z).ty)))return;
 if(id>=0)lend(id,z,creator,HardView|(lent?Lent:0));
 else{int from=root(z);if(dying(from))fail(14,call.pos);}};
 // A parameter that is given away is not shown.
 Decl&f=d[callee(call)];int q=0;
 if(int z=receiver(call)){if(!(f.moves&1))one(z,f.muts&1);q=1;}
 for(int z=call.a;z;z=node(z).next,q++)if(!(f.moves>>q&1))one(z,f.muts>>q&1);}
 // `..base` moves the fields that are not listed.
 D void rest(const Node&v){
 int ty=node(v.b).ty;if(types.kind(ty)==Instance)ty=types.a(ty);
 if(ty<Named||ty>=Open)return;
 Decl&s=d[ty-Named];
 for(int q=0;q<s.count;q++){
 bool listed=false;for(int z=v.a;z;z=node(z).next)listed|=same(node(z).pos,s.fields[q]);
 if(!listed&&!plain(s.types[q])){fail(12,node(v.b).pos);return;}}}
 // For a generic result, Copy does not remove a trait's obligation to
 // name borrowed inputs. Compute unlisted origins in evaluation order,
 // borrowing ctx and scope before usage and collect initialize them.
 D __noinline__ void implResult(){
 if(d[self->owner].tag!=Impl)return;
 int ty=self->ret;
 while(types.kind(ty)==OptionOf)ty=types.a(ty);
 if(!param(ty))return;
 Decl&sig=d[self->home+1+self->slot];
 for(int i=0;i<h->nl;i++)h->scope[i]=i<self->count;
 for(int q=t[sig.begin].mate+1;q<sig.end;q++)if(eq(q,W("from"))&&k(q+1)=='{'){
 int end=t[q+1].mate;
 for(q+=2;q<end;q++)if(k(q)=='a')for(int i=0;i<sig.count;i++)
 if(same(q,sig.fields[i]))h->scope[i]=0;
 break;}
 ctx[0]=0;
 for(int j=1;j<=h->nn;j++){
 Node&v=node(j);int leak=0;
 switch(v.op){
 case Var:if(v.b>0)leak=h->scope[v.b-1];break;
 case Member:case Index:case Typed:case Move:case Propagate:case Return:leak=ctx[v.a];break;
 case Call:
 if(v.b>0&&!v.a&&eq(v.pos,"clone")){leak=ctx[v.b];break;}
 if(callee(v)<0||d[callee(v)].tag!=Enum)break;
 case Variant:for(int z=v.a;z;z=node(z).next)leak|=ctx[z];break;
 case Let:case Assign:if(v.c>0)h->scope[v.c-1]|=ctx[v.a];break;
 case If:leak=ctx[v.b]|ctx[v.c];break;
 case Match:for(int z=v.b;z;z=node(z).next)leak|=ctx[node(z).a];break;
 case Block:for(int z=v.a;z;z=node(z).next)leak=ctx[z];break;
 case Contract:case TaskScope:case TaskTimeout:case Provide:leak=ctx[v.b];break;}
 ctx[j]=leak;
 if(leak&&(v.op==Return||j==h->root)){fail(14,v.pos);return;}}}
 // A scope can retain a task or token in a local vector. Recognize the
 // resolved std operations, never an application method with the same name.
 D int scopePush(int j){
 int arg=j,up=abs(role[j]);
 if(up&&node(up).op==Move){arg=up;up=abs(role[up]);}
 if(!up)return 0;
 Node&v=node(up);int c=callee(v);
 if(c<0||v.a!=arg||v.b<=0||node(v.b).op!=Var)return 0;
 Decl&f=d[c];
 return f.space==StdSpace&&f.member&&eq(f.name,"Vec")&&
 (eq(f.member,"push")||eq(f.member,"push_linear"))?up:0;}
 D bool taskList(int ty){
 if(types.kind(ty)!=Instance)return false;
 // What is in the list is asked first: of most lists it is no Task, and vecElement() compares names.
 int elem=types.a(types.b(ty));if(types.kind(elem)!=Instance)return false;
 int t=types.a(elem)-Named;
 return unsigned(t)<unsigned(Job::base)&&d[t].space==StdTasksSpace&&eq(d[t].name,"Task")&&vecElement(*this,ty);}
 // The list must start empty inside the scope. Check uses before the
 // push too, so that no alias can take a later addition out of the block.
 D __noinline__ bool localList(int call,int token,bool tasks){
 int end=-h->locals[token].ref,id=root(node(call).b);
 if(id<=token||call>=end||(walked+=h->nn)>1<<18)return false;
 bool local=false;
 for(int z=1;z<=h->nn;z++){
 Node&v=node(z);
 if(v.op==Let&&v.c==id+1){
 Node&init=node(v.a);int c=callee(init);
 local=(init.op==Vector&&!init.a)||(c>=0&&d[c].space==StdSpace&&d[c].member&&
 eq(d[c].name,"Vec")&&(eq(d[c].member,"new_linear")||eq(d[c].member,"new")||eq(d[c].member,"with_capacity")));
 continue;}
 if(v.op==Assign&&v.c==id+1)return false;
 if(v.op==Part)for(int q=v.c;q;q=int(h->ir[q-1].val))if(h->ir[q-1].a==id)return false;
 if(v.op!=Var||v.b!=id+1)continue;
 if(!local||z>=end)return false;
 int up=abs(role[z]);
 if(up&&node(up).op==Call&&node(up).b==z&&node(up).a&&scopePush(node(up).a)==up)continue;
 if(!tasks){
 // A token may be inspected in place, never extracted.
 int at=z+1;
 while(at<end&&(node(at).op!=Index||node(at).a!=z))at++;
 if(at>=end)return false;
 int use=abs(role[at]),c=use?callee(node(use)):-1;
 if(c<0||node(use).b!=at||d[c].space!=StdTasksSpace||!d[c].member||
 !eq(d[c].name,"CancelToken")||!eq(d[c].member,"is_cancelled"))return false;
 continue;}
 if(!up||node(up).op!=Move)return false;
 int use=abs(role[up]);if(!use||use>=end)return false;
 Node&to=node(use);
 if(to.op==ForIn&&to.b==up&&node(to.a).op==PatBind&&node(to.a).b){
 h->locals[node(to.a).b-1].ref=ScopedTask;continue;}
 int c=callee(to);if(c<0||d[c].tag!=Fn||d[c].generics)return false;
 int q=position(use,up);
 if(q<0||q>=d[c].count||!(d[c].moves>>q&1)||d[c].types[q]!=v.ty||
 !plain(to.ty)||linear(to.ty))return false;
 // A helper can forward a task through another parameter, even a
 // record field. Accept plain values and buffers of plain values only.
 for(int k=0;k<d[c].count;k++)if(k!=q){
 int ty=d[c].types[k],elem=vecElement(*this,ty);
 if(elem)ty=elem;
 if(!plain(ty)||linear(ty))return false;}}
 return local;}
 // A pushed job borrows its captures until scope exit, even after drain.
 // Check the enclosing loop too, since a later iteration can write before
 // reaching this same push again.
 D __noinline__ bool retained(int id,int token,int at){
 if(id<0||id>=token)return false;
 int end=-h->locals[token].ref,start=at;
 if((walked+=end)>1<<18)return false;
 for(int q=at+1;q<end;q++){
 int begin=body(node(q));if(begin&&begin<=at)start=min(start,begin);}
 for(int q=start;q<end;q++){
 Node&v=node(q);
 if((v.op==Assign&&v.c==id+1)||(v.op==Set&&root(v.a)==id))return false;
 if(isPlace(q)&&root(q)==id&&(mode(q)==Lend||gives(v.ty,mode(q),place(q).index)))return false;}
 return true;}
 // A scope token is a view of its hidden local, even though its bits copy.
 // A holder must be created inside the block and bound after the token.
 // Use the ordinary view list for aliases and aggregate fields. Follow calls
 // returning records conservatively, even for a result without a view marker.
 D __noinline__ bool scopedPlace(int j){
 int from=root(j),owner=h->locals[from].ref<0?from:-1;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next){
 if(!(items[q].flags&HardView))continue;
 int id=root(items[q].place);
 if(id>=0&&h->locals[id].ref<0)owner=max(owner,id);}
 if(owner<0)return false;
 if(int call=scopePush(j);call&&localList(call,owner,false))return true;
 int end=-h->locals[owner].ref;
 for(int z=j;z>0&&z<end;){
 if(mode(z)==Unused)return true;
 Fate o=fate(z);
 if(!o.at)break;
 if(o.holder>=0){
 if(o.holder<=owner||o.creator>=end||node(o.creator).op!=Let)break;
 lend(o.holder,j,o.creator,HardView,from==owner);
 return true;}
 int up=abs(role[o.at]);
 if(!up||up>=end||up<=z)break;
 Node&call=node(up);int dest=callee(call);
 if(dest<0||d[dest].muts||d[dest].fails)break;
 if(call.ty>0&&call.ty<Named&&!param(call.ty))return true;
 z=up;}
 fail(13,node(j).pos);return true;}
 // Error records and successes both cross the worker boundary. A token
 // is copyable but still points into the enclosing cancellation chain.
 D __noinline__ bool raceEscape(int ty){
 if(ty<Named)return param(ty);
 int seen[24],n=0;bool full=false;
 auto addType=[&](int t){
 if(t<Named)return;
 for(int i=0;i<n;i++)if(seen[i]==t)return;
 if(n==24)full=true;else seen[n++]=t;};
 addType(ty);
 for(int i=0;i<n&&!full;i++){
 int q=seen[i],kind=types.kind(q);
 if(kind==SliceOf)return true;
 if(kind==FnOf||kind==BareFnOf||kind==Failing)continue;
 if(kind){
 addType(types.a(q));
 if(kind!=ArrayOf&&kind!=SimdOf)addType(types.b(q));
 }else if(q<Named+r->nf){
 Decl&s=d[q-Named];
 if((s.flags&Linear)||(s.space==StdTasksSpace&&eq(s.name,"CancelToken")))return true;
 if((s.tag==Struct||s.tag==Enum)&&s.views)return true;
 int count=s.tag==Struct?s.count:s.tag==Enum?s.arity:s.tag==Refined?1:0;
 for(int k=0;k<count;k++)addType(s.tag==Enum?s.params[k]:s.types[k]);}}
 return full;}
 // The worker can borrow a place until its task is consumed. Keep these
 // loans on the same holder that flow() checks for a linear obligation.
 D __noinline__ void forkLoans(int j){
 Node&v=node(j);int creator=aux(j),push=scopePush(j),id=-1;
 bool race=v.c<0;
 if(!v.c){fail(13,v.pos);return;}
 int token=abs(v.c)-1,endBlock=-h->locals[token].ref;
 if(race){
 if(!creator||node(creator).op!=RaceOk||raceEscape(v.ty)){fail(21,v.pos);return;}
 }else if(push){
 if(!localList(push,token,true)){fail(13,v.pos);return;}
 }else{
 if(mode(j)!=BindUse||!creator||node(creator).op!=Let||!node(creator).c||
    creator>=endBlock){fail(13,v.pos);return;}
 id=node(creator).c-1;
 h->locals[id].ref=ScopedTask;
 for(int z=creator+1;z<=h->nn;z++)if(node(z).op==Var&&node(z).b==id+1){
 int call=scopePush(z);if(!call)continue;
 if(!localList(call,token,true)){fail(13,node(z).pos);return;}
 push=call;}}
 // The result outlives the worker's frame, and a view in it would outlive these loans.
 if(!race&&types.kind(v.ty)==Instance&&showy(typeArgument(v.ty,0))){fail(21,v.pos);return;}
 // Backwards, so a closure comes before its body. low: where that of the outermost one around z begins.
 for(int z=v.b,end=first(v.b),low=INT_MAX;z>=end&&!r->error;z--){
 Node&a=node(z);
 if(z<low)low=INT_MAX;
 if(a.op==Closure)low=min(low,first(z));
 if((a.op==TaskFork&&a.c>=0)||(a.op==Return&&z<low)||(a.op==Assign&&a.c>0&&a.c<v.a)){fail(21,a.pos);return;}
 // A worker only reads what it captures. A method call lends its receiver without a `mut`.
 int to=a.op==Mut||a.op==Set||a.op==Move?a.a:isPlace(z)&&mode(z)==Lend?z:0;
 if(to){int at=root(to);if(at>=0&&at+1<v.a){fail(21,a.pos);return;}}
 // A call names a function value in the call itself. Only a parameter may hold one that a worker runs.
 if(a.op==Call&&!a.b&&callee(a)<0)
 for(int i=self->count;i<v.a-1;i++)if(same(a.pos,h->locals[i].name)){fail(21,a.pos);return;}
 if(a.op!=Var||a.b<=0||a.b>=v.a)continue;
 Local&l=h->locals[a.b-1];int ty=base(l.ty);
 if(linear(l.ty)||(a.b>self->count&&holds(*this,ty,false))){fail(21,a.pos);return;}
 // A number is copied when the worker starts, so it may change before the task is joined.
 if(ty<Named&&ty!=Str&&!param(ty))continue;
 if(race)continue; // No handle survives the expression.
 if(push){
 int from=a.b-1;
 if(!retained(from,token,j)){fail(13,a.pos);return;}
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)
 if(!retained(root(items[q].place),token,j)){fail(13,a.pos);return;}
 if(id<0)continue;}
 // Joining consumes the handle, never the element or its enclosing list.
 // Keep every transitive lender live under the same loan as the capture.
 int start=n;
 lend(id,z,creator,HardView);
 for(int q=start;q<n;q++)items[q].flags|=HardView;}}
 // Only a direct fork binding can be transferred into a checked list.
 D __noinline__ bool taskUse(int j){
 if(scopePush(j)){
 for(int z=j-1;z>0;z--)if(node(z).op==Let&&node(z).c==node(j).b&&node(node(z).a).op==TaskFork)return true;
 return false;}
 int up=abs(role[j]);if(up&&node(up).op==Move)up=abs(role[up]);
 int dest=up?callee(node(up)):-1;
 if(dest<0||dest>=Job::base)return false;
 Decl&f=d[dest];
 return f.space==StdTasksSpace&&f.member&&eq(f.name,"Task")&&
 (eq(f.member,"join")||eq(f.member,"join_ok")||eq(f.member,"cancel")||
  eq(f.member,"id")||eq(f.member,"is_finished"));}
 D void collect(){
 if(lists)for(int j=0;j<h->nl;j++)h->scope[j]=0;
 for(int j=0;j<self->count;j++)if(self->moves>>j&1&&self->types[j]>=Named&&(linear(self->types[j])||taskList(self->types[j])))add(Owed,-1-j,0,0);
 for(int j=1;j<=h->nn&&!r->error;j++){
 const int op=node(j).op,m=mode(j);if(inert(op))continue;
 // A local that is only read: nothing below applies. Most nodes that get here are one.
 if(op==Var&&m<=FieldUse&&!scoped&&!(node(j).c&Viewed))continue;
 Node v=node(j);
 if(m==Unused&&fresh(j)&&linear(v.ty))fail(17,v.pos);
 if(v.op==Call?v.a&&(v.b>0||node(v.a).next):v.op==CallOf)elements(j); // only beside another argument
 if(v.op==Set&&step(node(v.a).op))written(v.a,false);
 if(isPlace(j)){
 if(scoped){
 if(h->locals[root(j)].ref==ScopedTask){if(!taskUse(j)){fail(13,v.pos);return;}}
 else if(scopedPlace(j))continue;}
 // `view [T]` takes a slice. An array or a Vec does not become one there.
 if(v.c&Viewed&&v.op!=Call&&fate(j).viewed)fail(4,v.pos);
 if(m==Lend&&(step(v.op)||types.isSlice(v.ty)))written(j,true); // a plain local is no slice and in none
 if(m==BindUse){
 Node to=node(aux(j));int id=to.c-1;
 if(id<0)continue;
 bool slice=types.isSlice(v.ty);
 bool view=v.op==Range||v.c&Viewed||(!slice&&k(h->locals[id].name+1)==':'&&annotated(id)&&!plain(v.ty)&&!carrier(v.ty));
 if(view||slice||!plain(v.ty))lend(id,j,aux(j),(view?HardView:0)|(v.op==Range?Ranged:0)|(step(node(to.a).op)||node(to.a).op==Var?0:Joint),view||!slice||readOnly(root(j)));
 else if(h->scope[root(j)]&&holds(*this,v.ty,true))lend(id,j,aux(j),HardView,false);} // a copy shows the same
 else if(m==Taken&&!h->scope[root(j)]&&!readOnly(root(j))){put(j,Soft);take(j,Soft);}
 else if(m==Blend||m==Taken){
 // Only a view is taken along. An owner is copied.
 bool view=h->scope[root(j)]!=0&&(!plain(v.ty)||holds(*this,v.ty,true));
 // What a parameter lent stays its own: the new local is one more view of it.
 bool lent=false;if(view)for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)lent|=readOnly(root(items[q].place));
 int to=lent?aux(j):0;
 if(to&&node(to).op==Let&&node(to).c)lend(node(to).c-1,j,to,HardView|Joint,false);else to=0;
 int as=aux(j)?Soft:Yield; // without a local it is the result of the function
 // The local stays known, as it shows what this branch does.
 int about=aux(j)&&(node(aux(j)).op==Let||node(aux(j)).op==Assign)?aux(j):0;
 put(j,view&&!to?as:ReadUse,about);if(view&&!to)take(j,as);}
 else if(m==Keep&&unwritten(j))fail(12,v.pos);
 else if(m==Strict&&(number(v.ty)||v.ty==Bool)&&!(v.c&Viewed)); // a copy of a number shows and owes nothing
 else if((m==Strict||m==Keep||(m==Soft&&node(aux(j)).op==Assign&&node(aux(j)).c>0&&annotated(node(aux(j)).c-1)))&&stored(j));
 else if(m==Strict||m==Keep||m==Soft||m==Yield||m==Force)take(j,m);
 else if(m==Lend){
 for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)
 // Changing a container of views does not change what they show.
 if(readOnly(root(items[q].place))&&!(items[q].flags&HardView&&(types.kind(v.ty)==Instance||carrier(v.ty))))fail(12,v.pos);}}
 else if(v.op==TaskFork)forkLoans(j);
 else if(v.op==RaceOk){
 for(int q=v.c;q;q=types.b(q))if(raceEscape(types.a(q))){fail(21,v.pos);return;}}
 else if(v.op==Let&&v.c){
 int id=v.c-1,from=v.a;
 // A drain helper may own a task list without opening a scope itself.
 if(!isPlace(from)&&(linear(h->locals[id].ty)||taskList(h->locals[id].ty))&&(callee(node(from))<0||!(d[callee(node(from))].views>>ViewResult)))add(Owed,j,j,0);
 // A returned view may show anything that was lent to the call.
 if(callee(node(from))>=0&&d[callee(node(from))].views>>ViewHeld)shown(node(from),id,j);}
 else if(int c=callee(v);c>=0){
 if(d[c].views>>ViewHeld){
 if(m==Yield)shown(v,-1,j);
 else if(m==Strict&&d[c].tag!=Enum){
 Fate o=fate(j);if(o.at&&(mode(o.at)==Yield||o.holder>=0))shown(v,o.holder,mode(o.at)==Yield?j:o.creator);}}
 if(d[c].muts|d[c].moves)aliases(j);}
 // Of a call without a declaration, only an argument `mut x` changes anything. Most are built in, like len.
 else if(v.op==Closure||(hasMut&&(v.op==CallOf||v.op==Call)))mixed=true;
 else if(v.op==Build&&v.b&&root(v.b)>=0&&readOnly(root(v.b)))rest(v);
 else if(v.op==Move&&root(strip(j))>=0&&place(strip(j)).index)fail(14,v.pos);
 else if(v.op==ForIn){int at=strip(v.b);if(node(v.b).op!=Move&&root(at)>=0)add(LoopSource,at,v.b,HardView);}
 else if(v.op==PatBind&&m==PatUse&&v.b)bindPattern(j,v.b-1);
 else if(v.op==PatField&&m==PatUse&&!v.a&&v.b)bindPattern(j,v.b-1);}}
 // Whether place j lies among the items of a Vec, which every name of it shares. A record is copied.
 D __noinline__ bool shares(int j){
 for(;step(node(j).op);j=node(j).a)if(node(j).op==Index&&types.kind(base(node(node(j).a).ty))==Instance)return true;
 return false;}
 // Place j is written, or lent to be written. A slice that only shows something may not be, except
 // when it names a whole mut parameter. whole: j itself may be the slice.
 D __noinline__ void written(int j,bool whole){
 int id=root(j);if(id<self->count)return;
 bool slice=whole&&types.isSlice(node(j).ty);
 for(int z=j;step(node(z).op)&&!slice;z=node(z).a)slice=node(z).op!=Member&&types.isSlice(node(node(z).a).ty);
 if(slice||shares(j))for(int q=h->scope[id]-1;q>=0;q=items[q].next){
 Item&i=items[q];int from=root(i.place);
 if(readOnly(from)?slice||!(i.flags&HardView):slice&&i.flags&HardView&&(i.flags&(Lent|Ranged))!=Lent&&!(node(i.place).op==Var&&from<self->count&&self->muts>>from&1)){fail(12,node(j).pos);return;}}}
 // Whether nothing that belongs to the caller is reached through this local.
 D bool owned(int id){
 if(kept(id))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(kept(root(items[q].place)))return false;
 return true;}
 // Pass 3 follows items low..low+63, one bit each. Its records are too large for the stack, where
 // each word takes a cache line. They lie behind the operations, in space nothing uses yet.
 Entry*e;Frame*frames;int low,count,depth,top,inner; // depth: frames that fit. inner: see Frame::outer
 // The stack grows down by less than 2^32 bytes, so unsigned subtraction
 // gives its full displacement even when the low word wraps. Check the
 // payload walk and the generic argument walk it can enter.
 unsigned stackTop=unsigned(stackAt());
 D bool lowStack(){
 if(stackTop-unsigned(stackAt())<=StackBytes-StackReserve)return false;
 fail(8,self->name);return true;}
 // near[id&63] has the items whose place or holder is that local, near[64+(at&63)] those made at that node.
 // Null when there are so few that looking at all is cheaper.
 U*near;int*order; // order: which item each bit stands for, or null when they are in order
 D U every(){return count>63?~0ull:(1ull<<count)-1;}
 D U about(int id){return near?near[id&63]:every();}
 D Item&item(int q){return items[order?order[low+q]:low+q];}
 Flow now;U needs,reads;
 U roots,holders,makers; // hashed sets. makers: calls and assignments that made an item
 U hard,joint,owed,lent,mutable_,exclusive,handing;
 U brief;           // views that an assignment gave to a local, of a local that may end before it
 U after;           // places the ensures clauses read
 U seen;            // the lender was used after the borrow
 D __noinline__ void start(int from){
 low=from;count=min(64,n-low);top=0;inner=-1;
 char*p=(char*)(h->ir+h->no);U left=(char*)(h->ir+h->ops)-p,head=(U(count)*sizeof(Entry)+7)&~7ull;
 if(left<head){small();return;}
 e=(Entry*)p;p+=head;left-=head;near=nullptr;
 if(count>8&&left>=128*sizeof(U)){near=(U*)p;p+=128*sizeof(U);left-=128*sizeof(U);for(int q=0;q<128;q++)near[q]=0;}
 frames=(Frame*)p;depth=left/sizeof(Frame);
 brief=handing=roots=holders=makers=exclusive=hard=joint=owed=lent=mutable_=needs=reads=after=seen=0;
 for(int q=0;q<count;q++){
 Item&i=item(q);e[q]={i.holder,i.creator,-1,0,0,0,0,false,false,where(i)};U bit=1ull<<q;
 roots|=1ull<<(e[q].place.root&63);
 if(near){near[e[q].place.root&63]|=bit;if(i.holder>=0)near[i.holder&63]|=bit;near[64+(i.creator&63)]|=bit;}
 if(int op=node(max(i.creator,0)).op;op==Call||op==CallOf||op==Set)makers|=1ull<<(i.creator&63);
 if(int op=node(max(i.creator,0)).op;(op==Assign||op==Set)&&i.holder>=0&&i.flags&HardView&&e[q].place.root>=self->count&&dying(e[q].place.root))brief|=bit;
 if(i.holder>=0)holders|=1ull<<(i.holder&63);
 if(i.holder!=Moved)lent|=bit;
 if(i.holder==Passed)handing|=bit;
 if(i.holder==Owed)owed|=bit;
 if(i.flags&Joint)joint|=bit;
 if(i.flags&HardView)hard|=bit;
 if(i.flags&Lent)exclusive|=bit;
 if(e[q].place.root<self->count&&self->muts>>e[q].place.root&1)mutable_|=bit;}
 now=Flow{};now.fresh=now.bound=0;
 for(int q=0;q<count;q++)if(owed>>q&1&&item(q).place<0)now.held|=1ull<<q;}
 // Only enter() makes a frame that something goes back to. An If sets its exit itself.
 D void push(bool exit=true){if(top==depth){small();return;}Frame&f=frames[top++];f.kind=BranchFrame;f.saved=now;f.spoils=f.moves=0;if(exit)f.exit=Flow{};}
 D __noinline__ void enter(int kind,int at){push();if(r->error)return;frames[top-1].back=Flow{};frames[top-1].kind=kind;frames[top-1].start=at;frames[top-1].needs=needs;frames[top-1].reads=reads;frames[top-1].outer=inner;
 if(kind!=TryFrame)inner=top-1;
 if(kind==BodyFrame)now.gone&=joint; // a deferred action may find it filled again. A closure may not, see emptied()
 needs=reads=0;now.fresh=now.bound=0;}
 // Naming an owner for the last time moves it, which ends the views of it. If anything reads it later on some
 // path, the name was only a copy. So a use of the holder after it is held back until the walk ends.
 D __noinline__ void suspects(U w,int x){
 for(;w;w&=w-1){Entry&i=e[__ffsll(w)-1];if(!i.read&&(!i.suspect||x<i.suspect))i.suspect=x;}}
 D __noinline__ void rereads(U w){
 for(;w;w&=w-1){Entry&i=e[__ffsll(w)-1];i.read=true;i.suspect=0;}}
 // Local id is read: at the places over, or somewhere else in what was named as a whole.
 D __noinline__ void rereads(int id,U over){
 for(U w=now.named&about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id&&(e[q].whole||over&w&-w))rereads(w&-w);}
 D __noinline__ void names(const Place&p,U w,int x){
 now.named|=w;for(;w;w&=w-1){Entry&i=e[__ffsll(w)-1];i.read=false;i.named=x;i.whole=p.n<i.place.n;}}
 // Closure j ends. What it moved out of the locals around it, which only a spliced one may do.
 // spent: the linear ones it used up on every way.
 U spent,moved;
 // Whether argument o names local n only to make a new value of it, as in `a.clone()`. See handed().
 D __noinline__ bool remade(int n,int o){
 if(node(o).op==Closure)return false;
 for(int p=n+1;p<=o;p++){
 Node&v=node(p);int c=callee(v);
 if((v.op==Show||(v.op==Call&&(c<0||(d[c].tag!=Enum&&!(d[c].views>>ViewHeld)))))&&first(p)<=n)return true;}
 return false;}
 // Whether function c does nothing with its callback q but call it, and not in a closure or a deferred action.
 // An error of the callback could not leave c from there. Blood refuses these too (block_expand).
 D __noinline__ bool onlyCalled(int c,int q){
 Function*mine=h;h=Job::f+c;
 bool ok=d[c].body&&c!=r->entry&&h->nn>0&&(walked+=h->nn)<=1<<18;int last=0,name=ok?h->locals[q].name:0;
 for(int i=1;i<=h->nn&&ok;i++){
 Node v=node(i);v.op&=~Handed;
 if(v.op==Call&&!v.b&&callee(v)<0&&same(v.pos,name))last=i;
 else if(v.op==Var&&v.b-1==q)ok=false;
 else if((v.op==Closure||v.op==TaskFork||v.op==Defer)&&last>=first(i))ok=false;}
 h=mine;return ok;}
 // Refuses a callback that may fail, though its type does not say so, if the callee does more than call it. Values
 // play no part in this, so it does not wait for one to follow. The callbacks that @inline functions of the
 // library take without `fails` are only called, all of them. ready: the trees of the callees are there.
 D __noinline__ void callbacks(bool ready){
 walked=0;
 for(int j=1;j<=h->nn&&!r->error;j++){
 int c=callee(node(j));if(c<Job::base||!(d[c].flags&CallsBack))continue;
 int q=receiver(node(j))?1:0;
 for(int z=node(j).a;z&&q<d[c].count;z=node(z).next,q++){
 if(node(z).op!=Closure||node(z).c>=0||types.kind(d[c].types[q])!=FnOf||(ready&&onlyCalled(c,q)))continue;
 if(!ready)atomicOr(&r->shared->features,Doubtful);
 fail(9,node(z).pos);return;}}}
 // Whether function c uses up or changes its `move` parameter somewhere, run or not. To read it, to give it
 // another name or to return it does not count.
 D __noinline__ bool usesUp(int c,int param){
 int room;Ask*list=asks(room);if(room<1)return true;
 list[0]={c,param,0,{}};
 if(writes(list,1,room))return true;
 Function*mine=h;h=Job::f+c;bool yes=false;walked+=h->nn;
 for(int j=1;j<=h->nn&&!yes;j++){
 Node v=node(j);v.op&=~Handed;
 if(v.op==Build||v.op==Variant||v.op==Vector||v.op==Tuple)for(int z=v.a;z;z=node(z).next){
 Node&o=node(v.op==Build||(v.op==Variant&&v.b==2)?node(z).a:z);yes|=(o.op&~Handed)==Var&&o.b-1==param;}}
 h=mine;return yes;}
 // An @inline function with no error of its own gets no `?`: what a closure given to it fails with leaves for
 // the caller's try block from inside the call. Blood lets the other arguments be whole there, also a moved one,
 // unless the function uses it up.
 // back: how closure j, which has just ended, is left by an error. True if the code after the call runs only
 // when the closure ended without one.
 D __noinline__ bool escapes(int j,const Flow&back){
 int call=-role[j],c=call>0?callee(node(call)):-1;
 if(back.fresh==~0ull||c<0||!(d[c].flags&InlineHint))return false;
 int own=d[c].forwardRow?types.b(d[c].fails):d[c].fails;
 if(!d[c].forwardRow&&node(j).c>=0)return false; // see callbacks()
 if(own)return false;
 Flow kept=now;bool normal=!caught;
 now.gone|=back.gone&moved;now.held&=~(owed&~back.held);
 // back lies where usesUp() puts its list, so it is not read from here on.
 for(int o=argument(call,0);o;o=argument(call,o))if((node(o).op&~Handed)==Move&&root(strip(o))>=0){
 int id=root(strip(o));Place p=place(strip(o));
 if(!exact)doubt=true;
 bool used=!exact||usesUp(c,position(call,o));
 for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id){
 if(used?overlap(p,e[q].place):covers(p,e[q].place))now.gone=used?now.gone|(w&-w):now.gone&~(w&-w);}}
 raises(node(j).pos);now=kept;return normal;}
 D __noinline__ U taken(int j){
 Frame&f=frames[top-1];Node&v=node(j);U before=f.saved.gone,out=0;int runs=v.op==TaskFork?0:-1;
 for(U w=(now.gone|f.exit.gone|f.back.gone)&~before;w;w&=w-1){
 U bit=w&-w;int q=__ffsll(w)-1,id=e[q].place.root,z=v.op==TaskFork?0:v.a; // v.a of a fork is no node
 while(z&&node(z).pos!=h->locals[id].name)z=node(z).next;
 if(z){if(((now.gone&~now.fresh)|(f.exit.gone&~f.exit.fresh))&~joint&bit&&node(z).b!=2)fail(node(z).b?16:12,v.pos);continue;}
 if(h->locals[id].name>=v.pos)continue;
 if(runs<0)runs=spliced(j);
 if(!runs){if(!(joint&bit))fail(14,v.pos);continue;}
 out|=bit;
 // No other argument may show it: the callee has both.
 int call=abs(role[j]);
 for(int o=argument(call,0);o;o=argument(call,o))if(o!=j&&(node(o).op==Closure||shows(node(o).ty)||base(node(o).ty)==Str))
 for(int n=first(o);n<=o;n++)if(node(n).op==Var&&root(n)==id&&!remade(n,o)){fail(15,node(n).pos);break;}}
 // A way that ended has every bit of fresh.
 U have=f.saved.held&owed,left=now.held|f.exit.held;
 if(have&&(now.fresh&f.exit.fresh)!=~0ull)spent=have&~left;
 if(spent){
 if(runs<0)runs=spliced(j);
 if(!runs)fail(14,v.pos);
 else if(runs<2||(f.back.fresh!=~0ull&&f.back.held&spent))fail(17,v.pos);}
 return out;}
 // What a closure at x moves out of a capture is for taken(), so there a name is never more than a copy.
 // A closure takes a captured value as a whole, so nodes from..to may not name a local that lost a part before.
 D __noinline__ void emptied(U gone,int from,int to){
 for(int j=from;j<to;j++)if(int id=node(j).op==Var?root(j):node(j).op==Assign?node(j).c-1:-1;id>=0)
 for(U w=gone&about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id&&e[q].inside<=to){fail(11,node(j).pos);return;}
 // In the literal that took it, a closure may do with it what a later element may.
 U kept=0;for(int j=from;j<to;j++)if(isPlace(j)&&mode(j)!=SubUse)for(U w=gone&about(root(j));w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==root(j)&&e[q].inside>to){
 if(readable(w&-w,j,mode(j))){fail(11,node(j).pos);return;}
 kept|=w&-w;}
 if(needs&gone&~kept)fail(11,node(from).pos);}
 D __noinline__ void captured(int x){
 for(int q=0;q<count;q++)if(e[q].named>x&&h->locals[e[q].place.root].name<x)e[q].suspect=0;}
 // What earlier passes of a loop did also holds at an exit from it.
 D void passed(Flow&o,Frame&f){
 o.out|=f.back.out;o.gone|=f.back.gone&~o.fresh;o.stale|=f.back.stale&~o.bound;
 o.named|=f.back.named&~o.bound;o.held|=f.back.held&~o.bound;o.used|=f.back.used&~o.bound;
 o.fresh|=f.saved.fresh;o.bound|=f.saved.bound;}
 D __noinline__ void leave(int x,bool loop){
 Frame&f=frames[--top];
 if(loop){
 f.back.join(now);
 // Short-circuiting can skip a pattern declaration, so the join loses
 // its fresh bit. Every use still requires that binding on this iteration.
 // A declaration outside this loop may instead be needed on the next pass.
 for(U w=f.back.gone&needs&~joint;w;w&=w-1){
 if(e[__ffsll(w)-1].born<unsigned(f.start)){fail(11,x);break;}
 needs&=~(w&-w);}
 if(f.back.stale&reads)fail(13,x);
 if(f.back.named){suspects(f.back.named&reads,x);rereads(f.back.named&needs);}
 seen|=f.back.out&needs;now=f.exit;
 if(top&&frames[top-1].kind==ElseFrame)passed(frames[top-1].exit,f);
 passed(now,f);
 }else{U seen=now.used;now=f.saved;now.used|=seen;}
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;}
 D void dies(){now=Flow{};}
 // Where to report that a deferred action uses what is gone: at that action, else at x.
 D __noinline__ int blame(int from,U bad,int x){
 for(int j=from;j<=h->nn;j++)if(node(j).op==Defer&&node(j).pos<x&&((U)(unsigned)node(j).ty<<32|(unsigned)node(j).c)&bad)return node(j).pos;
 return x;}
 D __noinline__ void exits(int x,bool failing){
 if(now.gone&mutable_&~joint)fail(16,x);
 if(now.named)rereads(now.named&(now.later|(failing?now.failing:after)));
 if(U bad=now.gone&~owed&(now.later|(failing?now.failing:after)))fail(11,blame(1,bad,x));
 if(now.held&owed&~(failing?now.failing:0))fail(17,x);}
 // Control leaves for the end of frame q or its next pass: what was deferred since that frame began runs now.
 D __noinline__ void unwind(int q,int x,bool failing){
 U later=now.later&~frames[q].saved.later,onError=now.failing&~frames[q].saved.failing;
 if(now.named)rereads(now.named&(later|(failing?onError:0)));
 if(U bad=now.gone&~owed&(later|(failing?onError:0)))fail(11,blame(frames[q].start,bad,x));
 needs|=(later|(failing?onError:0))&~now.fresh;
 if(failing)now.held&=~(onError&owed);
 now.gone|=frames[q].moves&(later|(failing?onError:0));
 now.stale|=now.held&frames[q].spoils;
 now.later&=~later;now.failing&=~onError;}
 // Whether a step of the layers in entry j of a provide can fail, or with late, a cleanup when the provide ends.
 // Only an error that `?` passes on counts.
 D __noinline__ bool provideRaises(int j,bool late){
 int list[MaxFields],n=0;list[n++]=node(j).c;
 for(int budget=1<<12;n&&budget>0;budget--){
 int l=list[--n];if(l<0)continue;
 if(d[l].tag==Group){for(int q=0;q<d[l].arity&&n<MaxFields;q++)list[n++]=d[l].params[q];continue;}
 if(d[l].tag!=Layer||!d[l].fallible)continue;
 Function&made=Job::f[l];if(made.nn<=0){if(!late)return true;continue;} // of the library, without its tree
 for(int z=made.tree[made.root].a;z;z=made.tree[z].next){
 Node&s=made.tree[z];if(((s.op&~Handed)==Defer)!=late||(late&&s.b))continue;
 int e=s.a;if(late)while((made.tree[e].op&~Handed)==Block&&made.tree[e].a)e=made.tree[e].a;
 if((made.tree[e].op&~Handed)==Propagate)return true;}}
 return false;}
 // An error goes to the innermost try block or catch, else out of the function. A closure ends the search.
 D __noinline__ void raises(int x){
 int q=top-1;while(q>=0&&frames[q].kind!=TryFrame&&frames[q].kind!=BodyFrame){if(frames[q].kind==DrainFrame)fail(17,x);q--;}
 if(q<0)exits(x,true);else{
 U later=now.later,onError=now.failing,held=now.held,stale=now.stale,gone=now.gone;unwind(q,x,true);ends(frames[q].start,x);frames[q].back.join(now);
 now.later=later;now.failing=onError;now.held=held;now.stale=stale;now.gone=gone;}}
 // The locals declared at node `from` or later end here. A linear value may not, and nothing shows the others any more.
 D __noinline__ void ends(int from,int x){
 for(U w=now.held&brief;w;w&=w-1)if(int q=__ffsll(w)-1;e[q].born>=unsigned(from))now.stale|=w&-w;
 if(!(now.held&owed))return;
 for(int q=0;q<count;q++)if(now.held&owed&1ull<<q&&e[q].creator>=from)fail(17,x);}
 D __noinline__ void declare(int id,int at){
 if(!((roots|holders)>>(id&63)&1))return;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(e[q].place.root==id){e[q].born=at;now.gone&=~bit;now.fresh|=bit;now.out&=~bit;if(owed&bit&&e[q].creator==at){now.held|=bit;now.failing&=~bit;}}
 if(e[q].holder==id&&bit&brief){now.stale&=~bit;now.held&=~bit;now.bound|=bit;} // assigned further on
 if(e[q].holder==id&&e[q].creator==at){
 now.stale&=~bit;now.named&=~bit;now.bound|=bit;now.held|=bit;now.out|=bit;now.used=hard&bit?now.used|bit:now.used&~bit;}}}
 // A closure takes a captured value as a whole, so to change a part of local id spoils every view of it made outside.
 D __noinline__ void changes(int id){
 U all=0;for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id)all|=1ull<<q;
 for(int q=inner;q>=0;q=frames[q].outer)if(frames[q].kind==BodyFrame)frames[q].back.stale|=all;}
 // A local that only names the value of its lenders takes it over: it is moved, or changed in place.
 D __noinline__ void claim(U mine,bool changed,int x){
 U group=mine&now.held&joint&~hard;
 if(group&&!(group&~now.used))fail(14,x);
 now.gone|=group&~now.used;
 U through=mine&now.held&~hard&~joint&~(changed?exclusive:0);
 if(through&now.used)fail(14,x);
 now.gone|=through;
 if(changed)through|=group; // a change shows in whichever lender it was
 for(U w=through;w;w&=w-1)if(int&took=e[__ffsll(w)-1].took;took<0)took=x;}
 // A callee reads its arguments when it runs, after all of them are made. So a view that argument from hands
 // on must still be good then: a later argument may have lent its place to be changed.
 // With changed, whether it shows this place, which another argument of the same call lends. When it is
 // negative, whether it views what closure -changed changes. That is refused whatever the callee does.
 // Every node comes after what it is made of. So one scan backwards does, which marks the parts whose value
 // goes into that of from and leaves out all others. Neither a list nor a recursion: both cost stack.
 int giver,lending; // the call and its argument that changed stands for
 D void mark(int j){if(j>0)node(j).op|=Handed;}
 D __noinline__ bool meet(int a,int b){return root(a)==root(b)&&overlap(place(a),place(b));}
 D __noinline__ bool shows(int ty){return !plain(ty)||holds(*this,ty,true);}
 D __noinline__ void handed(int from,int changed){
 int low=first(from);mark(from);
 for(int j=from;j>=low;j--){
 Node&v=node(j);
 if(!(v.op&Handed))continue;
 v.op&=~Handed;
 if(v.op==Closure)captures(j,changed);
 else if(v.op==Move||v.op==Mut)mark(v.a);
 else if(shows(v.ty)&&!(changed>0&&base(v.ty)==Str))switch(v.op){ // `mut` leaves a str that another argument shows
 case Block:{int z=v.a;while(z&&node(z).next)z=node(z).next;mark(z);break;}
 case If:mark(v.b);mark(v.c);break;
 case Default:mark(v.b);[[fallthrough]];
 case Typed:case Propagate:mark(v.a);break;
 case Match:for(int z=v.b;z;z=node(z).next)mark(node(z).a);break;
 case Build:case Variant:case Vector:case Tuple:
 for(int z=v.a;z;z=node(z).next)mark(v.op==Build||(v.op==Variant&&v.b==2)?node(z).a:z);
 if(v.op==Build)mark(v.b);
 break;
 case Call:{
 int c=callee(v);
 if(c<0||(d[c].tag!=Enum&&!(d[c].views>>ViewHeld)))break; // what it returns shows nothing
 mark(v.b);for(int z=v.a;z;z=node(z).next)mark(z);break;}
 case Member:if(root(j)<0){mark(v.a);break;} // a field of what a choice or a block gives
 [[fallthrough]];
 case Var:case Index:case Range:
 if(!changed)outdated(root(j),v.pos);
 else if((changed>0||view(j))&&hit(j,changed)&&!(changed>0&&spares(giver,lending,place(changed),place(j))))fail(changed<0?13:15,v.pos);
 j=first(j);}}}
 // A closure takes a local as a whole. The length of an array never changes.
 D __noinline__ void captures(int j,int changed){
 for(int q=first(node(j).b);q<j;q++)if(node(q).op==Var){
 int id=root(q),up=node(q+1).op==Member&&node(q+1).a==q?base(node(q).ty):0;
 if(id<0||h->locals[id].name>=node(j).pos||(up&&(types.isArray(up)||types.isSlice(up))))continue;
 if(!changed)outdated(id,node(q).pos);
 else if(hit(q,changed))fail(15,node(q).pos);}}
 D void outdated(int id,int x){
 if(id>=0)for(U w=now.stale&about(id);w;w&=w-1)if(e[__ffsll(w)-1].holder==id){fail(13,x);return;}}
 D __noinline__ void arguments(int j){for(int z=argument(j,0);z;z=argument(j,z))handed(z,0);}
 // What a callback returns may show an argument it only reads if the declared type of the formal it is
 // given to has a slice in its result. Anywhere else it may not. Runs last: it uses scope and bits of ctx.
 D int result(int ty){if(types.kind(ty)==Failing)ty=types.a(ty);return types.isFn(ty)?types.b(ty):0;}
 D __noinline__ bool showy(int ty){return ty&&holds(*this,ty,true);}
 // Whether a function of this type can only show what it reads: it takes no view for good.
 D __noinline__ bool lender(int ty){
 if(types.kind(ty)==Failing)ty=types.a(ty);
 if(!types.isFn(ty)||!showy(types.b(ty)))return false;
 bool reads=false;
 for(int q=types.a(ty);q;q=types.b(q))if(types.kind(q)!=ConsMove)reads=true;else if(showy(types.a(q)))return false;
 return reads;}
 // The value of argument z, without the blocks around it.
 D int unwrap(int z){while(node(z).op==Block&&node(z).a){z=node(z).a;while(node(z).next)z=node(z).next;}return z;}
 // Argument z of call j, for formal q: marks a callback that may show what it reads.
 D __noinline__ void formal(int c,int q,int z){
 z=unwrap(z);if(!result(node(z).ty))return;
 if(c<0||(q<d[c].count&&showy(result(d[c].types[q]))))mark(z);
 else if(node(z).op!=Closure&&root(z)>=0&&lender(node(z).ty))fail(14,node(z).pos);}
 D __noinline__ void formals(int j){
 Node&v=node(j);int c=callee(v),recv=c>=0?receiver(v):0,q=0;if(c>=0&&d[c].tag==Enum)return;
 if(recv)formal(c,q++,recv);
 for(int z=v.op==Call?v.a:v.b;z;z=node(z).next)formal(c,q++,z);}
 D void made(int j){
 Node&v=node(j);bool open=v.op&Handed;v.op&=~Handed;
 if(!open&&(v.op==Closure?yields(j):(v.op==Var||v.op==Member)&&root(j)<0&&lender(v.ty)))fail(14,v.pos);}
 // In the scan of yields(): 1 when node j is or shows an argument, 2 when it is a view of one.
 D int tint(int j){return j>0?ctx[j]>>4&3:0;}
 D bool tinted(int j){int m=tint(j);return m&2||(m&&showy(node(j).ty));}
 // Whether the result of closure c shows an argument it does not take by move. One scan over its body.
 D __noinline__ bool yields(int c){
 // The type of the closure may still name a type parameter of the callee.
 int ty=node(node(c).b).ty;if(ty!=Bottom&&ty!=Str&&!showy(ty))return false;
 for(int z=node(c).a;z;z=node(z).next)if(node(z).b!=2)for(int i=0;i<h->nl;i++)if(h->locals[i].name==node(z).pos)h->scope[i]=c*2;
 int out=0;
 for(int j=first(node(c).b);j<=c;j++){
 Node&v=node(j);int m=0;
 switch(v.op){
 case Var:if(v.b>0&&h->scope[v.b-1]>>1==c)m=h->scope[v.b-1]&1?3:1;break;
 case Range:if(tint(v.a))m=3;break;
 case Member:case Index:m=tint(v.a)!=0;break; // a part of a view is no view
 case Typed:case Move:case Mut:case Propagate:m=tint(v.a);break;
 case Default:m=tint(v.a)|tint(v.b);break;
 case Let:case Assign:if(v.c>0){if(tinted(v.a))h->scope[v.c-1]=c*2|tint(v.a)>>1;else if(v.op==Let)h->scope[v.c-1]=0;}break;
 case Set:if(int id=root(v.a);id>=0&&tinted(v.b))h->scope[id]=c*2|1;break;
 case PatBind:case PatField:if(v.b>0){
 int at=aux(j);if(node(at).op==LetPat||node(at).op==ForIn)at=node(at).b;at=strip(at);
 int id=root(at);m=at<j?tint(at):id>=0&&h->scope[id]>>1==c?1|(h->scope[id]&1)*2:0;
 h->scope[v.b-1]=m?c*2|m>>1:0;m=0;}break;
 case If:m=tint(v.b)|tint(v.c);break;
 case Match:for(int z=v.b;z;z=node(z).next)m|=tint(node(z).a);break;
 case Block:for(int z=v.a;z;z=node(z).next)m=tint(z);break;
 case Build:case Variant:case Vector:case Tuple:
 for(int z=v.a;z;z=node(z).next)if(tinted(v.op==Build||(v.op==Variant&&v.b==2)?node(z).a:z))m=3;
 if(v.op==Build)m|=tint(v.b);
 break;
 case Call:case CallOf:
 if(callee(v)>=0&&d[callee(v)].tag==Enum){for(int z=v.a;z;z=node(z).next)if(tinted(z))m=3;}
 // What a call returns may show any argument. If one of them is none of c's, it may be that one: only the
 // body of the callee could tell, so this is let through.
 else if(showy(v.ty)){
 bool other=false;
 for(int z=argument(j,0);z;z=argument(j,z))if(node(z).ty>=Named||node(z).ty==Str){if(tint(z))m=3;else other=true;}
 if(other)m=0;}
 break;
 case Return:if(!out&&tinted(v.a))out=j;break;
 case Closure:
 if(j==c)return out||tinted(v.b);
 if(tinted(v.b))m=3;
 if(out>=first(v.b)){m=3;out=0;}
 break;}
 if(v.c&Viewed&&m&&(v.op==Member||v.op==Index||v.op==Var))m=3;
 ctx[j]=(ctx[j]&~0x30)|m<<4;}
 return false;}
 // What place j is a part of. A block of nothing but j, and `move j`, are j itself.
 D __noinline__ int partOf(int j){
 int up=abs(role[j]);while(up&&(node(up).op==Move||(node(up).op==Block&&!node(node(up).a).next)))up=abs(role[up]);
 return up;}
 // The tuple or list literal that place j is an element of, or 0.
 D int literalOf(int j){int up=partOf(j);return up&&(node(up).op==Tuple||node(up).op==Vector)?up:0;}
 // An owner named as an element of a tuple or list literal is given away when the literal is made. Later
 // elements may still borrow it, go through it, or read a number in it. They may not name it again.
 D __noinline__ U readable(U bad,int j,int m){
 Node&v=node(j);int up=partOf(j),op=node(up).op,ty=node(j).ty;
 bool range=v.op==Range||(v.op==Member&&node(v.a).op==Range),length=v.op==Member&&!(v.c&~Viewed)&&!range; // the length of a str reads all of it
 bool borrows=m==ReadUse&&up&&(op==ForIn||op==Show||(op==Call&&!(!node(up).a&&eq(node(up).pos,"clone"))));
 bool number=ty<Named&&ty!=Str&&!param(ty)&&(step(v.op));
 if(length||!(borrows||number||range))return bad;
 for(U w=bad;w;w&=w-1){int in=e[__ffsll(w)-1].inside;if(j<in&&(range||in!=up))bad&=~(w&-w);}
 return bad;}
 // Whether use m of a place of type ty moves it. index: the place lies in a list.
 D __noinline__ bool gives(int ty,int m,bool index){
 if(m==Force)return true;
 if((m!=Strict&&m!=Keep&&m!=Soft&&m!=Yield)||copies(ty))return false;
 return m==Keep||(m==Strict?!(index&&plain(ty)):!(m==Yield&&self->views>>ViewResult)&&!plain(ty));}
 // Which of the views w that assignments to parts of a local gave it do not matter to a use of its part p:
 // those in other parts, and for a write also those it replaces.
 D __noinline__ U apart(U w,const Place&p,bool write){
 U all=0;
 for(;w;w&=w-1){
 Node&by=node(e[__ffsll(w)-1].creator);if(by.op!=Set)continue;
 Place o=place(by.a);U bit=w&-w;if(o.index||p.index)continue;
 if(!overlap(o,p))all|=bit;
 else if(write&&covers(p,o)){all|=bit;now.stale&=~bit;now.named&=~bit;now.held&=~bit;now.used&=~bit;now.bound|=bit;}}
 return all;}
 D __noinline__ void access(int j,int m){
 int id=root(j),x=node(j).pos;
 if(!((roots|holders)>>(id&63)&1))return;
 Place p=place(j);U over=0,same=0,above=0,below=0,mine=0;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(e[q].holder==id)mine|=bit;
 if(e[q].place.root!=id)continue;
 bool in=covers(p,e[q].place),out=covers(e[q].place,p);
 if(in)below|=bit;
 if(out&&!in)above|=bit;
 if(in&&out)same|=bit;
 if(in||out)over|=bit;}
 bool write=m==SubUse;
 U touched=write?above:over;
 U bad=now.gone&touched,allowed=0;if(bad&&!write){allowed=bad;bad=readable(bad,j,m);allowed&=~bad;}
 if(bad&~joint)fail(11,x);
 // A consumed joint view took one of its lenders. The others stay usable, but not all of them.
 if(bad&joint)for(int q=0;q<count;q++)if(bad&joint&1ull<<q){
 now.gone&=~(1ull<<q);U rest=0;
 for(int o=0;o<count;o++)if(joint>>o&1&&e[o].holder==e[q].holder)rest|=1ull<<o;
 if(!(now.gone&rest))fail(14,x);}
 needs|=touched&~now.fresh&~allowed;
 if(write&&!p.n){now.stale&=~mine;now.named&=~mine;now.bound|=mine;now.held&=~mine;now.used&=~mine;}
 else{
 if(mine&brief)mine&=~apart(mine&brief,p,write);
 if(now.stale&mine)fail(13,x);
 if(now.named&mine)suspects(now.named&mine,x);
 reads|=mine&~now.bound;}
 if(now.named&&(!write||p.n))rereads(id,over);
 if(inner>=0&&p.n&&(write||m==Lend))changes(id);
 if(write&&p.index&&mine&now.held&&shares(j))claim(mine,true,x);
 if(write&&p.index){now.stale|=now.held&over;return;} // some element, so nothing is known to be replaced
 if(write){
 now.stale|=now.held&(above|(below&(now.used|now.named)));
 now.gone&=~below;now.fresh|=below;now.named&=~below;now.held&=~below;now.used&=~below;now.out&=~below;
 return;}
 now.stale|=over&now.held&hard&exclusive; // a view that may be written is the only way to its place
 now.used|=touched&now.held;seen|=touched&now.out;
 if(handing&&m==ReadUse)for(U w=handing&about(id);w;w&=w-1)if(int q=__ffsll(w)-1;item(q).place==j){U bit=w&-w;now.stale&=~bit;now.bound|=bit;now.held|=bit;now.used|=bit;}
 // The names of a pattern are borrowed when its subject is read.
 if(m==Peek)for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;item(q).place==j&&e[q].holder>=0&&node(e[q].creator).op>=PatBind&&node(e[q].creator).op<=PatField)now.out|=1ull<<q;
 int ty=node(j).ty;
 bool takes=gives(ty,m,p.index);
 if((m==BindUse||m==Peek)&&!p.index&&node(j).op!=Range&&!plain(ty)&&over&now.held&&owned(id))names(p,over&now.held,x);
 if(!takes&&m!=Lend)return;
 U spoilt=over&now.held;if(spoilt&&!takes)spoilt&=~spared(j,p,spoilt);
 now.stale|=spoilt;
 if(node(j).op==Range)return;
 claim(mine,m==Lend,x);
 if(!takes)return;
 now.gone|=same&~lent;
 if(U w=same&~lent)for(int in=literalOf(j);w;w&=w-1)e[__ffsll(w)-1].inside=in;
 if(owed&now.held)for(int q=0;q<count;q++)if(owed>>q&1){
 // Consuming a view of a linear value consumes that value.
 bool his=e[q].place.root==id;
 for(int z=h->scope[id]-1;z>=0&&!his;z=items[z].next)his=root(items[z].place)==e[q].place.root;
 if(his)now.held&=~(1ull<<q);}}
 // The items that deferred action v spoils when it runs, held or not. views: those it reads through. moves:
 // the places it leaves moved out.
 U views,moves;
 D __noinline__ U spoils(int v){
 U all=0;views=moves=0;
 for(int j=first(v);j<=v;j++){
 int id=-1,m=mode(j);Place p;
 if(isPlace(j)){
 id=root(j);p=place(j);
 if(m!=SubUse||p.n)for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].holder==id)views|=w&-w;
 if(gives(node(j).ty,m,p.index))for(U w=about(id)&~lent;w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id&&covers(p,e[q].place)&&covers(e[q].place,p))moves|=w&-w;
 if(m!=Lend&&m!=SubUse&&m!=Force&&((m!=Strict&&m!=Keep)||copies(node(j).ty)))continue;
 }else if(node(j).op==Assign){
 id=node(j).c-1;p=Place{id,0,{},false};
 if(id>=0)for(U w=about(id);w;w&=w-1)if(e[__ffsll(w)-1].place.root==id)moves&=~(w&-w);} // filled again
 if(id<0)continue;
 if(inner>=0)changes(id);
 U hit=0;for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id&&(covers(p,e[q].place)||covers(e[q].place,p)))hit|=w&-w;
 if(hit&&m==Lend&&isPlace(j))hit&=~spared(j,p,hit);
 all|=hit;}
 return all;}
 D __noinline__ void defers(const Node&v){
 U all=spoils(v.a);
 for(int q=top-1;q>=0;q--){if(!v.b||frames[q].kind==TryFrame)frames[q].spoils|=all;if(!v.b||frames[q].kind==TryFrame||frames[q].kind==BodyFrame)frames[q].moves|=moves;if(q==inner)break;}}
 // Block v ends and its deferred actions run, the last one first. Each kept what it uses in its own node.
 D __noinline__ void settle(const Node&v){
 U read=0,spoilt=0,used=0,given=0; // used: by the actions before this one, which run after it
 bool runs=now.later||~now.fresh||~now.bound; // false on a way that ended before: its actions ran there
 for(int z=v.a;z;z=node(z).next)if(node(z).op==Defer){
 U uses=(U)(unsigned)node(z).ty<<32|(unsigned)node(z).c;
 if(now.gone&uses&~owed&~now.failing)fail(11,node(z).pos);
 if(!node(z).b)needs|=uses&~now.fresh;
 now.later&=~uses;now.failing&=~uses;
 if(node(z).b)continue;
 rereads(now.named&uses);
 U all=spoils(node(z).a)&now.held;
 if(moves&used)fail(11,node(z).pos);
 used|=uses;if(runs)given|=moves;
 if(all&read||now.stale&views)fail(13,node(z).pos);
 suspects(now.named&views,node(z).pos);
 read|=views;spoilt|=all;}
 now.stale|=spoilt;now.gone|=given;}
 int failed; // the first error of the groups walked so far. A local here costs the kernel a register
 int from,to;bool inside,deferred; // the nodes to walk. inside: they lie in a loop, a closure or a deferred action. deferred: there
 // is a deferred action or a rule outside all loops and closures
 // A borrowed match leaves the owner live, but an enum arm that carries
 // no linear part has nothing to pay back on this path.
 D __noinline__ void enumArm(int j){
 int at=aux(j);
 // Only a top-level arm pattern has the match as its parent.
 if(node(at).op!=Var||role[at]<=0||role[j]!=-role[at]||node(role[at]).op!=Match)return;
 int ty=base(node(at).ty),kind=types.kind(ty);
 int id=kind==Instance?types.a(ty):kind==OptionOf?Named+OptionItem:kind==ResultOf?Named+ResultItem:ty;
 if(id<Named||id>=Open)return;
 Decl&s=d[id-Named];if(s.tag!=Enum)return;
 Args here{ty,0,nullptr};
 for(int k=0;k<s.generics;k++)if(linear(typeArgument(ty,k)))here.mask|=1u<<k;
 // An alternative discharges the owner only if every choice is free of it.
 bool alternatives=node(j).op==PatOr;
 for(int z=alternatives?node(j).a:j;z;z=alternatives?node(z).next:0){
 if(node(z).op!=PatVariant)return;
 int tag=memberOf(*this,s,node(z).pos);
 if(tag<0)return;
 for(int k=0;k<s.width(tag);k++)if(needsDrop(s.params[s.types[tag]+k],&here))return;}
 for(U w=now.held&owed;w;w&=w-1)
 if(e[__ffsll(w)-1].place.root==root(at))now.held&=~(w&-w);}
 // On a failed conjunction the last test either failed or never ran.
 // Only its fresh pattern bindings are absent on every such path. A
 // binding from an earlier test can still be owed when a later test fails.
 D __noinline__ U missHeld(int j){
 U held=now.held;
 Node&test=node(node(j).b);
 if(test.op==Is&&fresh(test.a))for(U w=held&owed;w;w&=w-1){
 int at=e[__ffsll(w)-1].creator;
 if(at>test.a&&at<=test.b)held&=~(w&-w);}
 return held;}
 D void flow(int group){
 start(group);
 if(inside&&!r->error)enter(BodyFrame,from);
 for(int j=from;j<=to&&!r->error;j++){
 for(int q=ctx[j]>>4&255;q&&!r->error;q>>=2)enter(q&3,j);
 if(r->error)return;
 Node&v=node(j);
 switch(v.op){
 case Var:case Member:case Index:case Range:if(isPlace(j))access(j,mode(j));break;
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))partUse(h->ir[q-1].a,v.pos,j);break; // see Lower::part
 case Let:if(v.c)declare(v.c-1,j);break;
 case PatOr:case PatVariant:if((now.held&owed)&&mode(j)==PatUse)enumArm(j);break;
 case PatBind:case PatField:if(v.b&&mode(j)==PatUse&&node(aux(j)).op!=ForIn)declare(v.b-1,j);break;
 case LetPat:
 if(v.c)now=frames[--top].saved;
 created(j);break;
 case Assign:{
 // The target is a whole local, so build its place by hand.
 int id=v.c-1;if(id<0||!((roots|holders)>>(id&63)&1))break;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(owed&bit){if(e[q].place.root==id){if(now.held&bit)fail(17,v.pos);now.held|=bit;}continue;}
 if(e[q].place.root==id){
 if(now.held&(now.used|now.named)&bit)now.stale|=bit;
 now.gone&=~bit;now.fresh|=bit;now.named&=~bit;now.held&=~bit;now.used&=~bit;now.out&=~bit;}
 if(e[q].holder==id){
 now.stale&=~bit;now.named&=~bit;now.bound|=bit;
 if(e[q].creator==j){now.held|=bit;now.out|=bit;now.used|=hard&bit;}
 else{now.held&=~bit;now.used&=~bit;}}}
 break;}
 case Set:access(v.a,SubUse);if(makers>>(j&63)&1)created(j);break;
 case Return:{
 int q=top-1;while(q>=0&&frames[q].kind!=BodyFrame){if(frames[q].kind==DrainFrame)fail(17,v.pos);q--;}
 if(q<0)exits(v.pos,false);else{unwind(q,v.pos,false);frames[q].exit.join(now);}
 dies();break;}
 case RaceOk:if(v.b)raises(v.pos);break;
 case Propagate:raises(v.pos);break;
 case Using:if(provideRaises(j,false))raises(v.pos);break;
 case Provide:for(int z=v.a;z;z=node(z).next)if(provideRaises(z,true)){raises(v.pos);break;}break;
 case CallOf:case Call:if(now.stale)arguments(j);if(makers>>(j&63)&1)created(j);break;
 case Break:if(inner>=0){if(frames[inner].kind==DrainFrame)fail(17,v.pos);ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner&&frames[inner-1].kind==ElseFrame?inner-1:inner].exit.join(now);}dies();break;
 case Continue:if(inner>=0){ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner].back.join(now);}dies();break;
 case If:case ForElse:frames[top-1].exit.join(now);now=frames[--top].exit;break;
 case And:case Or:case Default:now.join(frames[--top].saved);break;
 case Arm:ends(first(v.b),v.pos);frames[top-1].exit.join(now);now=frames[top-1].saved;break;
 case Match:now=frames[--top].exit;break;
 case Try:
 // Without a catch the failed path produces Err and rejoins the success path.
 if(v.c||node(v.a).op==Block){
 if(!v.c)frames[top-1].exit.join(now);
 now=frames[--top].exit;}
 break;
 case Fail:raises(v.pos);dies();break;
 case Block:
 if(j!=(node(h->root).op==Contract?node(h->root).b:h->root))ends(first(j),v.pos);
 settle(v);break;
 case ForIn:
 if(frames[top-1].kind==DrainFrame)ends(frames[top-1].start,v.pos);
 for(int q=0;q<count;q++)if(e[q].creator==v.b&&e[q].holder==LoopSource){
 Frame&f=frames[top-1];U bit=1ull<<q;
 // The list may change on a way that leaves the loop, when each item was a copy. A way back needs the list.
 bool copy=node(v.b).op!=Mut&&givesCopies(node(v.b).ty);
 if(top>1&&frames[top-2].kind==ElseFrame){Flow&o=frames[top-2].exit;if(!copy&&o.stale&bit)fail(13,v.pos);o.held&=~bit;}
 if((now.stale|f.back.stale|(copy?0:f.exit.stale))&bit)fail(13,v.pos);
 f.exit.held&=~bit;f.back.held&=~bit;now.held&=~bit;}
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case Loop:
 // Every way back gives the values of the loop anew.
 for(int z=v.a;z;z=node(z).next)for(U w=about(node(z).c-1);w;w&=w-1){
 int q=__ffsll(w)-1;
 if(e[q].place.root==node(z).c-1)frames[top-1].back.gone&=~(1ull<<q);
 if(e[q].holder==node(z).c-1)frames[top-1].back.stale&=~(1ull<<q);}
 [[fallthrough]];
 case While:case For:if(v.op==While&&(now.held&(owed|brief)))ends(frames[top-1].start,v.pos);
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case TaskFork:case Closure:
 if(U gone=frames[top-1].saved.gone&~joint)emptied(gone,frames[top-1].start,j);
 spent=0;moved=taken(j);
 // What it changes stays changed for the views made outside.
 {Flow&o=frames[top-1].exit;U spoilt=(now.stale&~now.bound)|(o.stale&~o.bound)|(frames[top-1].back.stale&frames[top-1].saved.held),normal=(now.gone|o.gone)&moved;
 inner=frames[top-1].outer;leave(v.pos,false);now.stale|=spoilt;now.gone|=normal;now.held&=~spent;
 if(v.op!=Closure||!escapes(j,frames[top].back))now.gone|=moved;}
 captured(v.pos);break;
 case Rule:if(v.b){
 // Checked at every normal exit, on what is left then.
 U uses=needs&~owed;inner=frames[top-1].outer;leave(v.pos,false);after|=uses;}break;
 case Defer:{
 // The action runs at the end of the block: remember its uses, and undo its moves.
 U uses=needs&~owed,spent=frames[top-1].saved.held&~now.held&owed;
 U before=frames[top-1].needs;inner=frames[top-1].outer;leave(v.pos,false);needs=before; // needed when it runs
 if(v.b)now.failing|=uses|spent;else{now.later|=uses;now.held&=~spent;}
 node(j).c=(int)uses;node(j).ty=(int)(uses>>32);
 // A jump out of a frame runs it too.
 defers(v);break;}}
 if(int p=role[j];p>0){ // a negative one is only for fate()
 Node&up=node(p);
 switch(up.op){
 case If:if(j!=up.b){
 push(false);
 if(!r->error&&v.op==And&&(now.held&owed))frames[top-1].saved.held=missHeld(j);
 }else{frames[top-1].exit=now;now=frames[top-1].saved;}break;
 case Match:case And:case Or:case Default:case LetPat:push();break;
 case Try:if(up.c||node(j).op==Block){
 // From here on the frame is that of the arms: caught states enter, all results leave.
 Frame&f=frames[top-1];Flow&caught=f.back;
 if(node(j).op==Call||node(j).op==CallOf)caught.join(now);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;caught.fresh|=f.saved.fresh;caught.bound|=f.saved.bound;
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 f.kind=BranchFrame;f.exit=now;f.saved=now=caught;}break;
 case While:{
 U held=now.held;
 if(v.op==And&&(held&owed))now.held=missHeld(j);
 frames[top-1].exit.join(now);now.held=held;break;}
 case For:case ForIn:
 if(role[p]>0&&node(role[p]).op==ForElse){push();if(!r->error)frames[top-1].kind=ElseFrame;}
 enter(LoopFrame,j+1);if(r->error)break;
 if(up.op==ForIn)created(j);
 // Exhaustion happens before binding an item, including on an empty input.
 Frame&loop=frames[top-1];loop.exit.join(now);
 if(up.op==ForIn){
 U before=now.held;
 for(int q=first(up.a);q<=up.a;q++)if((node(q).op==PatBind||node(q).op==PatField)&&node(q).b)declare(node(q).b-1,q);
 // Leaving early discards the remaining items even if this one was consumed.
 if(now.held&owed&~before){loop.kind=DrainFrame;loop.start=first(up.a);}}
 break;}}}
 if(to==h->nn)exits(self->name,false);
 reported();
 }
 // What only the end of the walk decides. It may have stopped at an error that comes later in the source.
 D __noinline__ void reported(){
 if(r->error==8||r->error==ShortBody)return;
 int code=0,x=0;
 for(int q=0;q<count;q++){
 if(seen>>q&1&&e[q].took>=0&&(!code||e[q].took<x)){code=14;x=e[q].took;}
 if(e[q].suspect&&(!code||e[q].suspect<x)){code=13;x=e[q].suspect;}}
 if(code){r->error=0;fail(code,x);}}
 D __noinline__ void created(int at){
 for(U w=near?near[64+(at&63)]:every();w;w&=w-1)if(int q=__ffsll(w)-1;e[q].creator==at){
 U bit=1ull<<q;
 if(e[q].holder==Passed){if(now.stale&bit)fail(13,node(item(q).place).pos);now.held&=~bit;continue;} // the call runs
 now.stale&=~bit;now.named&=~bit;now.bound|=bit;now.held|=bit;now.out|=bit;now.used=(now.used&~bit)|(hard&bit);}}
 D __noinline__ void partUse(int id,int x,int j){
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;
 if(e[q].place.root==id){if(now.gone>>q&1&&j>=e[q].inside)fail(11,x);needs|=w&-w&~now.fresh;}
 if(e[q].holder==id&&now.stale>>q&1)fail(13,x);}}
 // More than 64 items. Most locals matter only from their declaration to where they are last named, so
 // a group needs only the statements in between. Where that is not so, it walks the whole function.
 int*since,*last,*stmt,*begins;
 D __noinline__ bool plan(){
 int nodes=h->nn+1,nl=h->nl,have=h->ops+1-2*nodes-answersRoom(nodes)-5*n;
 if(have<n+2*nl+2*nodes)return false;
 // since, last: where a local is declared and last named. since is -1 when it matters everywhere.
 // stmt: the statement around a node, but for a statement the block it is in. begins: where a statement begins, else 0.
 since=(int*)(items+n)+n;last=since+nl;stmt=last+nl;begins=stmt+nodes;order=since-n;
 for(int q=0;q<nl;q++)since[q]=last[q]=0;
 auto name=[&](int id,int j,bool born){
 if(id<0||id>=nl)return;
 if(!since[id])since[id]=born?j:-1;
 last[id]=j;};
 for(int j=1;j<=h->nn;j++){
 Node&v=node(j);
 switch(v.op){
 case Var:name(v.b-1,j,false);break;
 case Let:name(v.c-1,j,true);break;
 case PatBind:case PatField:name(v.b-1,j,true);break;
 case Assign:name(v.c-1,j,false);break;
 case Loop:for(int z=v.a;z;z=node(z).next)name(node(z).c-1,j,false);break;
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))name(h->ir[q-1].a,j,false);break;
 // What a deferred action or a rule names matters until the end of the block or function.
 case Defer:case Rule:for(int q=first(j);q<j;q++)if(node(q).op==Var&&node(q).b)since[node(q).b-1]=-1;break;}}
 // Blocks come after what they contain, so backwards the outer ones are seen first.
 for(int j=0;j<nodes;j++)stmt[j]=begins[j]=0;
 int now=0,deep=0; // deep: where the outermost loop, closure or deferred action begins
 for(int j=h->nn;j>0;j--){
 while(now&&j<(begins[now]&~Inside))now=around(stmt[now]);
 if(begins[j])now=j;else stmt[j]=now;
 Node&v=node(j);
 if(deep&&j<deep)deep=0;
 if(!deep)deep=body(v);
 if(v.op==Block){int at=first(j);for(int z=v.a;z;z=node(z).next){begins[z]=at|(deep&&deep<=at?Inside:0);stmt[z]=j;at=z+1;}}}
 // Items that matter for long come first, so that they do not widen the other groups.
 int to=0,a,b;
 for(int q=0;q<n;q++)if(!range(q,a,b))order[to++]=q;
 for(int q=0;q<n;q++)if(range(q,a,b))order[to++]=q;
 return true;}
 D int around(int j){return begins[j]?j:stmt[j];}
 // The nodes a..b between which item q matters, or false when that is most of the function.
 D __noinline__ bool range(int q,int&a,int&b){
 Item&i=items[q];if(i.holder==Owed||i.flags&Joint)return false;
 int id=root(i.place);if(id<0||since[id]<=0)return false;
 a=since[id];b=max(last[id],max(i.place,i.creator));if(i.creator>0)a=min(a,i.creator);
 if(i.holder>=0){if(since[i.holder]<=0)return false;a=min(a,since[i.holder]);b=max(b,last[i.holder]);}
 return b-a<=h->nn/8;}
 // One group. Before the first item comes to be there is nothing to follow, and nothing after the last use of
 // all its locals. So walk only the statements of the function's own block in between.
 D __noinline__ void trim(){
 if(deferred||node(h->root).op!=Block)return;
 int a=h->nn,b=0;bool open=!until;
 for(int q=0;q<n;q++){
 Item&i=items[q];int id=root(i.place);if(i.holder==Owed||i.place<=0||id<0)return;
 a=min(a,i.creator>0?min(i.creator,i.place):i.place);b=max(b,max(i.creator,i.place));
 open|=id<self->count&&self->muts>>id&1; // must be whole at every exit
 if(until){int x=until[id],y=i.holder>=0?until[i.holder]:0;open|=x<0||y<0;b=max(b,max(x,y));}}
 int begin=1,z=node(h->root).a;
 for(;z&&z<a;z=node(z).next)begin=z+1;
 from=begin;
 if(open)return;
 while(z&&z<b)z=node(z).next;
 if(z)to=z;}
 // Sets from, to and inside for the group that begins at q.
 D __noinline__ void window(int q){
 int low=h->nn,end=0,a,b;
 for(int z=q;z<n&&z<q+64;z++){if(!range(order[z],a,b))return;low=min(low,a);end=max(end,b);}
 // The innermost block around all of it, then the statements in it that begin and end the range.
 int z=around(end);
 while(z&&(begins[node(stmt[z]).a]&~Inside)>low)z=around(stmt[z]);
 int y=z?around(low):0;while(y&&stmt[y]!=stmt[z])y=around(stmt[y]);
 if(y){from=begins[y]&~Inside;to=z;inside=begins[y]&Inside;}}
};
// One block owns this graph between signatures and parsing.
// Defaults and clone generation retain their entire tree and IR.
// Each type has a list of parents. The first thread marking a parent
// links it onto its own work stack. A cycle cannot enqueue it twice.
KERNEL void payloadGraph(Job g,int2*graph){
 int n=g.r->nf-g.base;
 for(int i=threadIdx.x;i<n;i+=blockDim.x)graph[i]={0,0};
 __syncthreads();
 for(int i=threadIdx.x;i<n;i+=blockDim.x){
 graph[n+i].x=0;
 int id=g.base+i;Decl&v=g.d[id];
 if(v.tag!=Enum&&v.tag!=Struct)continue;
 Report local;Job job=g;
 if(!job.worker(local,false,Parsing))continue;
 if(job.keeps()){if(v.failure)continue;local.own=&v.failure;}
 Owner o{job,g.f+id,&v};
 int edge=2*n+v.begin-g.from,end=2*n+v.end-g.from;
 bool yes=v.flags&Linear;
 int count=v.tag==Struct?v.count:v.arity;
 for(int q=0;q<count&&!yes&&!local.error;q++){
 int ty=v.tag==Struct?v.types[q]:v.params[q];
 // What a field only shows is not the value's to use up.
 if(q<60&&v.views>>q&1&&o.sole(ty))continue;
 yes=o.payloadField(ty,graph,edge,end,o.slotText(v,q,v.tag==Enum));}
 graph[n+i].x=yes;}
 __syncthreads();
 for(int i=threadIdx.x;i<n;i+=blockDim.x)if(graph[n+i].x){
 int stack=-1;
 auto push=[&](int id){
 if(!(atomicOr(&g.d[g.base+id].facts,HasLinear)&HasLinear)){
 graph[id].y=stack;stack=id;}};
 push(i);
 while(stack>=0){
 int edge=graph[stack].x;stack=graph[stack].y;
 for(;edge;edge=graph[edge].y)push(graph[edge].x);}}}
// The walk itself, and once more, exact, when the first one leaves a doubt. That it calls itself also keeps its
// registers apart from those of the functions below it: as a loop, own took twice as many.
D __noinline__ void ownWalk(Owner&o,U&found,int part){
 Job&g=o;Function*h=o.h;const int room=o.room;int*const until=o.until;
 o.usage();o.collect();if(o.mixed&&!g.r->error)o.crossed();
 o.order=nullptr;bool many=o.n>64&&!g.r->error&&o.plan();
 if(!g.r->error){
 // Every group is walked, so that the first error does not depend on what shares a group.
 o.failed=0;
 for(int base=0;base<o.n&&o.failed!=8&&o.failed!=ShortBody;base+=64){
 o.from=1;o.to=h->nn;o.inside=false;if(many)o.window(base);else if(o.n<=64)o.trim();
 o.flow(base);
 if(g.r->error){o.failed=g.r->error;g.r->error=0;}}
 g.r->error=o.failed;
 if(h->owns&2&&!o.failed){
 for(int j=1;j<=h->nn&&!g.r->error;j++)if(o.node(j).op==Call||o.node(j).op==CallOf)o.formals(j);
 for(int j=1;j<=h->nn&&!g.r->error;j++)o.made(j);}}
 if(!g.r->error||g.r->error==8||g.r->error==ShortBody||!o.doubt||o.exact)return;
 // A long main is checked beside the others, whose trees may not be there yet. Then the request runs again.
 if(part==Main){atomicOr(&g.r->shared->features,Doubtful);return;}
 found=0;g.r->error=0;
 o.exact=true;o.n=o.steps=0;o.mixed=false;o.frames=nullptr;o.room=room;o.until=until;
 ownWalk(o,found,part);
 o.exact=false;}
// Everything about one function. found: its first error.
D inline void ownBody(Owner&o,int i,Decl&d,U&found,int part,bool inspect){
 Job&g=o;Function*h=g.f+i;bool impl=d.owner>=0&&d.tag==Fn;
 // pc is free until generate writes it.
 int nodes=h->nn+1,known=answersRoom(nodes),spare=h->ops+1-2*nodes-known;
 if(spare<0){g.fail(ShortBody,d.name);return;}
 o.h=h;o.self=&d;o.ctx=h->pc;o.role=h->pc+nodes;o.items=(Item*)(h->pc+2*nodes+known);o.room=spare/5;
 o.copied=d.copied|(d.owner>=0?g.d[d.owner].copied:0);o.stackTop=unsigned(stackAt());
 for(int q=0;q<known;q++)h->pc[2*nodes+q]=0;
 if(impl)o.implResult();
 if(!inspect||g.r->error)return;
 if(h->owns&FailingCallback){o.callbacks(part!=Main);if(g.r->error)return;}
 if(int kept=(h->nl+4)/5;kept<o.room){o.room-=kept;o.until=(int*)(o.items+o.room);}
 ownWalk(o,found,part);}
// What function i gives the walk to do. 0: nothing. 1: only the result of an impl. 2: its body.
D inline int duty(const Job&g,int i){
 const Decl&d=g.d[i];
 // Most functions end here, so what they are asked is read at once and not one after the other.
 const int owns=g.f[i].owns;
 if(!owns&(d.tag!=Fn|(d.owner<0&!d.moves)))return 0;
 if(!d.code()||(g.keeps()&&d.failure))return 0;
 if(owns)return 2;
 if(d.tag!=Fn)return 0;
 // An unused move parameter may still owe a nested payload even when
 // lowering saw no ownership operation in the body.
 for(U mask=d.moves;mask;mask&=mask-1){
 int ty=d.types[__ffsll(mask)-1];
 if(ty>=Composite||(ty>=Named&&ty<Open&&g.d[ty-Named].tag==Enum))return 2;}
 return d.owner>=0&&g.d[d.owner].tag==Impl;} // see implResult()
D __noinline__ void ownOne(Owner&o,int i,int part,bool inspect){
 Job&g=o;Report localReport;if(!g.worker(localReport,true,Owning))return;
 Decl&d=g.d[i];
 // Native task bodies consume their move arguments directly in IR.
 if(g.keeps()&&taskNative(g,d))return;
 // The first error waits here: a second walk may find that it is none.
 U found=0;localReport.own=&found;
 ownBody(o,i,d,found,part,inspect);
 if(!found)return;
 localReport.own=g.keeps()?&d.failure:nullptr;localReport.error=0;
 if(unsigned(found)==ShortBody){localReport.special=~(i-g.base);shortBody(&localReport,found>>32);return;}
 g.error(unsigned(found),found>>32);}
// Most functions have nothing to check. They leave before a report or a frame for the walk is set up.
KERNEL void own(Job g,int part){
 INDEX+g.base;
 // After an error in an earlier stage the declarations may be incomplete, see Job::worker().
 if(!g.mine(i,part)||(g.r->error&&g.r->pos>>StageShift<Owning))return;
 // The Job is copied to the stack once, as a part of the Owner.
 if(int what=duty(g,i)){Owner o{g};ownOne(o,i,part,what>1);}}
