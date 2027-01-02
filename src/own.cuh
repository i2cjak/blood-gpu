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
// Whole: a debt that only giving the whole value away pays.
// SliceRange marks only the edge to a local slice descriptor. Its backing
// storage has separate loans, inherited by the range in lend().
// Guess: what a result may show of an argument, going by the signature alone. The holder may well have its own
// memory, as Blood finds by reading the function, so writing to it is not refused.
// Stored: only for lend(). A call put it into its `mut` argument, which keeps only what its type has room for.
// Escapes: the holder is a parameter that the caller keeps, and the lender ends with the function. No way out of it
// may have such a loan. The bits from SourceAt on: 1 + the item that has to be held for it, or 0. Origin: such an item.
// Lasting: with Escapes, a lender that lives as long as the parameter but may change. It is wrong only once it has. In an item
// only: lend() takes Stored for the same bit off.
// Own: the flags that another holder inherits.
// Through: only for lend(). What the place itself names is shown too, as the holder may outlive that name.
// Or as the holder is a record: to change that one changes nothing of what the name stands for.
// Beyond: without Escapes, a record that what the holder shows was got from but does not lie in, see behindOnly(). The
// holder may not leave the function, but the record may change. Another holder inherits it. What lies behind the slice may
// not: the two bits from SourceAt on say which slice of the record, 3: none that can be written. See slices() and behind().
// Past: the same for lend(), with a bit for each such slice from the next one on.
// Given: without Escapes, a place that a name took its value from, of an owner here. To assign another value there changes
// nothing of what the name has. To move it or to lend it does. Only for what a new name gets: one from outside a loop
// could outlast the round that the old value ends with.
// Late: a loan the holder has only if its source came round a loop with it, see carried().
enum {HardView=1,ElementView=2,Joint=4,Lent=8,Ranged=16,Whole=32,SliceRange=64,Late=128,Through=256,Guess=512,Stored=1024,Lasting=1024,Beyond=1024,Escapes=2048,Origin=4096,Own=1023,SourceAt=13,Past=1<<13,Given=1<<15};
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
struct Frame{Flow saved,exit,back;U needs,reads,spoils,moves;int kind,start,outer,opened;}; // outer: the loop, defer or closure around it, or -1
// opened: the bits of ctx at the start that were used up when the frame was made, see again().
// Frame::moves: what the deferred actions of the frame move, see spoils().
// took: where the holder was consumed, or -1. suspect: where the holder was used after the lender was named, or 0.
// named: where that was. read: the lender is read again after that, so it was only copied. whole: more than this place was named.
// inside: the last literal that took the place as an element, or 0. See readable().
// born is the declaration node of the root local, zero for a parameter.
// A node index already fits the 20 high bits of ctx. Keep Entry the same size.
struct Entry{int holder,creator,took,suspect,named,inside;unsigned born:30,read:1,whole:1;Place place;U stored=0;}; // stored: see keptAt()
// What Decl::facts keeps, each once it is known. Below Known: see stores().
constexpr U Known=1ull<<32,Sound=1ull<<33,AllBits=1ull<<35; // the bit above Sound and AllBits: known not to be so. Bit 37 is HasLinear, 38 to 40 are those of holds()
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
 int backs; // those of readBack(), which asks for every call: it must not use up what the others need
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
 // A field that is a view is copied like a slice, whatever it shows.
 for(int q=0;q<count;q++)if((all||!(parts[q]==Str?viewField(v,q):q<60&&v.views>>q&1&&sole(parts[q])))&&!walk(parts[q],all,&here,level+1)){if(!r->error)atomicOr(&v.facts,no);return false;}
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
 // Whether a struct itself is declared linear. Its parts can not be given away one by one.
 D bool marked(int ty){
 ty=base(ty);int decl=(types.kind(ty)==Instance?types.a(ty):ty)-Named;
 return decl>=0&&decl<Open-Named&&d[decl].flags&Linear;}
 // Whether a value of this type must be consumed: one marked linear, and whatever holds such a value.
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
 if(d[decl].tag!=Enum&&d[decl].tag!=Struct)return false;
 if(kind==Instance){
 unsigned held=storedBy(decl);
 int slot=0;for(int q=types.b(ty);q;q=types.b(q),held>>=1,slot++)if(held&1&&linear(types.a(q),level+1)&&ownsParam(d[decl],slot))return true;}
 return d[decl].facts&HasLinear;}
 // Whether a field of struct s, or a payload of enum s, stores its type parameter other than behind a view.
 D __noinline__ bool ownsParam(Decl&s,int slot){
 bool fields=s.tag==Struct;
 for(int q=0,n=fields?s.count:s.arity;q<n;q++){
 int ty=fields?s.types[q]:s.params[q];
 if(!(q<60&&s.views>>q&1&&(sole(ty)||(fields&&eq(s.fields[q]+2,"view"))))&&stores(ty)>>slot&1)return true;}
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
 // The place that item i lends. A view that went into a parameter through a local has that local at i.place, and what it
 // shows in the item it came from.
 D int lender(const Item&i){
 const Item*at=&i;
 while(at->flags&Escapes&&unsigned(at->flags)>>SourceAt)at=items+(unsigned(at->flags)>>SourceAt)-1; // always an earlier one
 return at->place;}
 D Place where(const Item&i){
 if(i.holder!=Owed){const int at=lender(i);return i.flags&Escapes&&root(at)<0?Place{-1,0,{},false}:place(at);}
 int id=-1-i.place;if(id<0)id=node(i.place).op==Let?node(i.place).c-1:node(i.place).b-1;
 Place p{id,0,{},false};for(int q=max(i.next,0);q;q>>=10)p.part[p.n++]=q&1023; // see owe()
 return p;}
 D bool layered(int id){return id>=0&&h->locals[id].ref==LayerState;}
 D bool readOnly(int id){return layered(id)||(id<self->count&&!((self->muts|self->moves)>>id&1));}
 // What the caller or the layer keeps.
 D bool kept(int id){return layered(id)||(id<self->count&&!(self->moves>>id&1));}
 // The arrays of this function are too small. The whole compile runs again with larger ones, see own().
 D __noinline__ void small(){fail(ShortBody,self->name);}
 D void add(int holder,int at,int creator,int flags){
 if(n>=room&&until){until=nullptr;room+=(h->nl+4)/5;blunt|=borrows>0;borrows=0;}
 if(n>=room){small();return;}
 items[n]={holder,at,creator,flags,-1};
 if(holder>=0){items[n].next=h->scope[holder]-1;h->scope[holder]=n+1;}
 n++;}
 // A pattern, and a debt, can descend through generic payloads. Keep their type argument
 // lists on the current path instead of constructing substituted types.
 struct Args{int ty;unsigned mask;const Args*outer;};
 // The local bound at node `at` must be consumed. Each linear part that a tuple or a struct without the mark
 // holds is a debt of its own, since each may be given away alone. Its path, up to three fields of ten bits
 // from the outside in, lies in next, which only the items of a holder use. What lies deeper is one debt.
 D __noinline__ void owe(int at,int creator,int ty,const Args*args=nullptr,int path=0,int level=0){
 if(r->error)return;
 ty=base(ty);
 while(param(ty)&&args){ty=typeArgument(args->ty,ty-Param);args=args->outer;}
 int kind=types.kind(ty),was=n,q=0;
 if(level<3&&kind==TupleOf){
 for(int z=types.a(ty);z&&q<1022;z=types.b(z),q++)if(needsDrop(types.a(z),args))owe(at,creator,types.a(z),args,path|(q+1)<<10*level,level+1);
 }else if(level<3&&(!kind||kind==Instance)){
 int decl=(kind?types.a(ty):ty)-Named; // what the library declares is taken apart only there
 if(decl>=Job::base&&decl<Open-Named&&d[decl].tag==Struct&&!(d[decl].flags&Linear)&&d[decl].count<1023){
 Decl&s=d[decl];Args here{ty,0,args};
 if(kind)for(int k=0;k<s.generics;k++)if(needsDrop(typeArgument(ty,k),args))here.mask|=1u<<k;
 for(;q<s.count;q++)if(needsDrop(s.types[q],&here)&&!lentSlot(s,q,false,&here))owe(at,creator,s.types[q],&here,path|(q+1)<<10*level,level+1);}}
 if(n>was||r->error)return;
 add(Owed,at,creator,0);if(n>was)items[n-1].next=path;}
 // holder now views the place at, and everything that place itself views.
 U rebound;int borrows;bool loops,blunt,comes; // hashed locals that a loop assigns, or that show what such a local does. borrows: see lentLate()
 // blunt: some of those loans are missing, so loopRange() guesses. comes: there are Late items.
 // Loans from those locals lie at the end of the room, as items that no list has.
 D __noinline__ void lentLate(int holder,int at,int creator){
 if(!loops||holder<0||holder>=h->nl)return;
 if(n>=room-1){blunt=true;return;}
 rebound|=1ull<<(holder&63);items[--room]={holder,at,creator,0,-1};borrows++;}
 // What another holder gets of the flags of a loan. With Escapes the bit of Beyond is Lasting, which says something else.
 D static int inherited(int flags){return flags&(flags&Escapes?Own:Own|Beyond|3<<SourceAt|Given);}
 // A loop may give a local another lender after something else took what it showed. On the next pass
 // that holder shows the new lender too. The walk decides at the creator whether the source has it.
 D __noinline__ void carried(){
 int made=0;Item*const list=items+room;
 for(int k=0;k<n;k++){
 Item from=items[k];
 if(from.holder<0||!(from.flags&HardView)||!(from.flags&Late||node(max(from.creator,0)).op==Assign))continue;
 for(int z=borrows-1;z>=0;z--){
 Item to=list[z];if(root(to.place)!=from.holder||to.holder==root(lender(from)))continue;
 bool have=false;for(int q=0;q<n&&!have;q++)have=items[q].holder==to.holder&&items[q].creator==to.creator&&items[q].place==lender(from);
 if(have)continue;
 if(made==64||n>=room){blunt=true;return;}
 items[n++]={to.holder,lender(from),to.creator,(inherited(from.flags)&~(Joint|Given))|Late,k};made++;comes=true;}}}
 // All calls from runFrom to runTo that made a loan are statements of one block, so that each runs only after those before it.
 // rewritten: hashed locals that something in the function assigns, all or a part.
 int runFrom,runTo;U rewritten;
 D __noinline__ void sameRun(int call){
 if(call==runTo)return;
 int z=call>runTo&&runTo&&mode(runFrom)==Unused?runTo:0;
 for(int steps=0;z&&z<call;z=node(z).next)if(++steps>64){z=0;break;}
 runTo=call;if(z!=call)runFrom=call;}
 D __noinline__ void lend(int holder,int at,int creator,int flags,bool direct=true,bool out=false){
 int from=root(at);if(from<0||from==holder)return;
 if(node(creator).op==Call)sameRun(creator); // all of them, as had() goes by it
 if(rebound>>(from&63)&1)lentLate(holder,at,creator);
 // What the holder of a store can show. A number is not asked about.
 const int into=h->locals[holder].ty;const bool asked=flags&Stored,sight=asked&&annotated(holder);flags&=~Stored;
 auto fits=[&](int z){return !asked||(root(z)!=holder&&((node(z).ty<Named&&node(z).ty!=Str)||reaches(into,sight,node(z).ty)));};
 if(direct&&fits(at)){
 bool sliceRange=node(at).op==Range&&node(node(at).a).op==Var&&from>=self->count&&
                 h->scope[from]&&types.isSlice(h->locals[from].ty);
 const int own=(flags&(Past-1)&~Through)|(sliceRange?SliceRange:0);
 if(!(flags&Past))add(holder,at,creator,own);
 else for(int q=0;q<4;q++)if(flags>>(SourceAt+1+q)&1)add(holder,at,creator,own|Beyond|q<<SourceAt);}
 // `f(mut a, mut b)` gives each what the other shows. Without a look at what the holder has from the same call already,
 // a row of such calls would double the items with each one. What it has from a call before this one in the same block says
 // the same too, as long as nothing assigns either of the two: that view is still held, or the use in this call is refused.
 auto had=[&](int place,int flags){
 const bool lasts=flags&HardView&&!((rewritten>>(holder&63)|rewritten>>(root(place)&63))&1);
 int q=h->scope[holder]-1;
 for(int steps=0;q>=0&&steps<64;q=items[q].next,steps++){
 const int by=items[q].creator;if(by!=creator&&(!lasts||by<runFrom||by>creator||node(by).op!=Call))break;
 if(items[q].place==place&&items[q].flags==flags)return true;}
 return false;};
 // What a call shows of a `mut` record may not be written where it lies behind a view in that record. So it is not the
 // only way to get there: `k = p.key()` with p: { src: raw } leaves raw to be read. Nor is an item of `for h in mut l`
 // the only way to an array that l shows, so `h.s = q` may read q again.
 const bool behind=flags&(HardView|ElementView)&&flags&Lent&&!types.isSlice(base(node(at).ty));
 const int by=node(creator).op;const bool first=by!=Assign&&by!=Set&&by!=Call;
 for(int q=h->scope[from]-1;q>=0&&!r->error;q=items[q].next)if(!out||items[q].flags&HardView){
 const int place=lender(items[q]),own=(inherited(items[q].flags)&(first?~0:~Given))|(flags&(ElementView|Joint|(behind&&items[q].flags&HardView?0:Lent)|Ranged|Guess))|(flags&Through&&!(items[q].flags&Lent)?HardView|(first&&!(items[q].flags&HardView)&&!kept(root(place))?Given:0):0);
 if((!asked||!had(place,own))&&fits(place))add(holder,place,creator,own);}} // had() first, as it costs less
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
 // What the branches of a result name, a bit each. 1: what a read parameter lent. 2: a new value, or a place the function owns.
 D __noinline__ int results(int j,int level=0){
 Node&v=node(j);if(!j||v.ty==Bottom||level>40)return 0;
 if(v.op==Block){int z=v.a;while(z&&node(z).next)z=node(z).next;return results(z,level+1);}
 if(v.op==If)return results(v.b,level+1)|results(v.c,level+1);
 if(v.op==Match){int seen=0;for(int z=v.b;z;z=node(z).next)seen|=results(node(z).a,level+1);return seen;}
 int id=v.op==Var||step(v.op)?root(j):-1;
 if(id<0)return 2;
 if(readOnly(id))return id>=self->count||self->views>>min(id,60)&1?0:1;
 if(id<self->count)return 2;
 return k(h->locals[id].name+1)==':'&&annotated(id)?0:2;}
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
 D int typeArgument(int ty,int slot){
 if(types.kind(ty)!=Instance)return slot?types.b(ty):types.a(ty);
 int q=types.b(ty);while(q&&slot--)q=types.b(q);
 return types.a(q);}
 D bool needsDrop(int ty,const Args*args){
 return linear(ty)||(args&&args->mask&&(stores(ty)&args->mask));}
 // A tuple or struct pattern is irrefutable if all its leaves bind or ignore a value.
 // Its pattern nodes are contiguous in postorder.
 D bool totalPattern(int j){
 if(!j)return true;
 int start=j;while((node(start).op==PatTuple||node(start).op==PatStruct||node(start).op==PatField)&&node(start).a)start=node(start).a;
 for(;start<=j;start++){
 Node&v=node(start);
 if(v.op!=PatTuple&&v.op!=PatStruct&&v.op!=PatField&&v.op!=PatWild&&(v.op!=PatBind||!v.b))return false;}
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
 // Whether the type parameters `want` stand in type ty, written at token `at`, only behind a `view`.
 D __noinline__ bool behindViews(int ty,int at,unsigned want,int level=0){
 if(!(params(ty)&want)||eq(at,"view"))return true;
 if(level>8||lowStack())return false;
 if(eq(at,"std")&&k(at+1)=='.')at+=2;
 const int kind=types.kind(ty);at=partText(ty,at);if(!at)return false;
 if(kind==TupleOf){
 for(int q=types.a(ty);q;q=types.b(q)){if(!at||!behindViews(types.a(q),at,want,level+1))return false;at=afterComma(at);}
 return true;}
 if(!behindViews(types.a(ty),at,want,level+1))return false;
 if(kind!=ResultOf)return true;
 at=afterComma(at);return at&&behindViews(types.b(ty),at,want,level+1);}
 // The same for a field of a struct, or for a payload of an enum.
 D __noinline__ bool lentSlot(Decl&s,int slot,bool variant,const Args*args){
 if(slot>=60||!(s.views>>slot&1))return false;
 int ty=variant?s.params[slot]:s.types[slot];if(sole(ty))return true;
 int at=slotText(s,slot,variant);return at&&onlyViews(ty,at,args);}
 // A nested choice such as .Err(.Full { item } | .Closed { item }) can
 // cover the whole payload. Count each variant only once, with total fields.
 D __noinline__ bool totalChoice(int j){
 if(node(j).op!=PatOr||!node(j).a)return false;
 int ty=base(node(node(j).a).ty),kind=types.kind(ty);
 int id=kind==Instance?types.a(ty):kind==OptionOf?Named+OptionItem:kind==ResultOf?Named+ResultItem:ty;
 if(id<Named||id>=Open)return false;
 Decl&s=d[id-Named];if(s.tag!=Enum)return false;
 U seen[MemberWords]={};int count=0;
 for(int z=node(j).a;z;z=node(z).next){
 Node&v=node(z);if(v.op!=PatVariant)continue;
 int tag=memberOf(*this,s,v.pos);if(tag<0||seen[tag/64]>>(tag%64)&1)continue;
 bool full=true;
 for(int q=v.a;q;q=node(q).next)if(!totalPattern(v.c&2?node(q).a:q))full=false;
 if(full){seen[tag/64]|=1ull<<(tag%64);count++;}}
 return count==s.count;}
 // A top-level alternative covers a variant only if its fields cannot fail.
 D __noinline__ void remainder(int first,Decl&s,const Args*args){
 U covered[MemberWords]={};
 for(int z=first;z;z=node(z).next){
 Node&v=node(z);if(v.op!=PatVariant)continue;
 bool full=true;
 for(int q=v.a;q;q=node(q).next){
 int p=v.c&2?node(q).a:q;
 if(!totalPattern(p)&&!totalChoice(p))full=false;}
 if(full){int k=memberOf(*this,s,v.pos);if(k>=0)covered[k/64]|=1ull<<(k%64);}}
 for(int k=0;k<s.count;k++)if(!(covered[k/64]>>(k%64)&1)){
 if(s.flags&Linear){fail(17,node(first).pos);return;}
 for(int q=0;q<s.width(k);q++)if(needsDrop(s.params[s.types[k]+q],args)&&!lentSlot(s,s.types[k]+q,true,args)){fail(17,node(first).pos);return;}}}
 // A consuming pattern cannot discard a linear field. For a refutable binding the
 // failure path drops the subject too, so it must carry no remaining obligation.
 // inner: the pattern stands in a struct or a tuple. What is marked linear is not taken apart there.
 // inner: 1 in a struct or tuple, 2 in the payload of an enum, at any depth. There it is allowed if another part is given away, see apart().
 int unpacked=0;bool seeking=false,givesPart=false;
 D __noinline__ void parts(int j,int ty,bool test=false,int level=0,const Args*args=nullptr,int inner=0){
 if(r->error||far(level))return;
 if(level>40){fail(8,self->name);return;}
 Node v=node(j);ty=base(ty);
 while(param(ty)&&args){ty=typeArgument(args->ty,ty-Param);args=args->outer;}
 if(v.op==PatBind){if(seeking&&!copies(ty))givesPart=true;return;}
 if(v.op==PatOr){
 for(int z=v.a;z;z=node(z).next)parts(z,ty,test&&z==v.a,level+1,args,inner);
 return;}
 if(v.op==PatTuple&&types.kind(ty)==TupleOf){
 for(int z=v.a,q=types.a(ty);z&&q;z=node(z).next,q=types.b(q))
 if(seeking||(node(z).op!=PatBind&&needsDrop(types.a(q),args)))parts(z,types.a(q),false,level+1,args,inner==2?2:1);
 return;}
 if(v.op!=PatStruct&&v.op!=PatVariant){if(needsDrop(ty,args))fail(17,v.pos);return;}
 if(!seeking&&inner&&v.op==PatStruct&&marked(ty)){if(inner==1){fail(17,v.pos);return;}unpacked=v.pos+1;}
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
 if(seeking){ // a field by its name alone is given too
 int part=variant?s.params[start+q]:s.types[q];
 if(sub)parts(sub,part,false,level+1,&here);
 else if(z){for(const Args*in=&here;param(part)&&in;in=in->outer)part=typeArgument(in->ty,part-Param);givesPart|=!copies(part);}}
 else if(!z||(sub&&node(sub).op!=PatBind)){
 int part=variant?s.params[start+q]:s.types[q];
 if(needsDrop(part,&here)&&!lentSlot(s,variant?start+q:q,variant,&here)){
 if(!z)fail(17,v.pos);
 else parts(sub,part,false,level+1,&here,variant||inner==2?2:1);}}
 if(!named&&z)z=node(z).next;}}
 // The patterns that take a value of type ty apart: the arms from j on, or j alone. A linear struct in the payload of an
 // enum may only be opened there if some arm gives another owned part away.
 D __noinline__ void apart(int j,bool arms,int ty,bool test=false){
 unpacked=0;
 for(int z=j;z;z=arms?node(z).next:0)parts(arms?node(z).b:z,ty,test);
 if(!unpacked||r->error)return;
 const int at=unpacked-1;seeking=true;givesPart=false;
 for(int z=j;z;z=arms?node(z).next:0)parts(arms?node(z).b:z,ty,test);
 seeking=false;if(!givesPart)fail(17,at);}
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
 // Whether `h.x = value` replaces all that local h can show: no other field can hold a view, and the value is not made of h.
 // The same for `h.in.x = value`, where no record on the way has another such field.
 D __noinline__ bool replaces(const Node&v){
 int at=v.a;
 for(int deep=0;node(at).op==Member;at=node(at).a){
 const Node&to=node(at);const int part=(to.c&~Viewed)-1;Decl*s=structOf(node(to.a).ty);if(!s||part<0||part>=s->count||++deep>8)return false;
 auto shows=[&](int q){const int ty=s->types[q];return viewField(*s,q)||generic(ty)||holds(*this,ty,true)||holds(*this,ty,false);};
 if(!shows(part))return false; // most often a number
 for(int q=0;q<s->count;q++)if(q!=part&&shows(q))return false;}
 if(at==v.a||node(at).op!=Var)return false;
 const int id=root(at);if(id<self->count)return false;
 for(int z=first(v.b);z<=v.b;z++)if(node(z).op==Var&&root(z)==id)return false;
 return true;}
 D void usage(){
 Node*const all=h->tree;auto node=[all](int j)->Node&{return all[j];}; // h stays the same here, so this is read once
 int*z=ctx,*end=role+h->nn+1; // role lies behind ctx
 if((U)z&4)*z++=0;
 for(;z+1<end;z+=2)*(U*)z=0;
 if(z<end)*z=0;
 deferred=hasMut=loops=blunt=comes=lists=false;rebound=rewritten=0;borrows=runFrom=runTo=gots=sought=knows=0;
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
 if(!deep&&(deep=body(v))){loops=true;late=v.op==Defer||v.op==Rule;deferred|=late;}
 // A slot for a view takes what any branch shows, so nothing blends.
 if((v.op==If||v.op==Match)&&(m==BindUse||m==Yield)&&(m==Yield?(leaves(j)==3||results(j)==3)&&!linear(v.ty):leaves(j)==3)&&!types.isSlice(v.ty)&&!(m==Yield?self->views>>ViewResult:node(about).op==Let&&node(about).c&&annotated(node(about).c-1)))m=m==BindUse&&node(about).op==Let&&node(about).c&&h->scope[node(about).c-1]?Taken:Blend;
 switch(v.op){
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))name(h->ir[q-1].a,j);break;
 case Block:for(int z=v.a;z;z=node(z).next){if(!node(z).next)role[z]=-j;put(z,node(z).next?Unused:m,about);}break;
 case If:role[v.a]=role[v.b]=j;role[v.c]=-j;put(v.b,m,about);put(v.c,m,about);break;
 case Match:
 // A tuple written as the subject is matched part by part, unless an arm names all of it.
 role[v.a]=j;if(node(v.a).op==Tuple){
 bool whole=false;for(int z=v.b;z;z=node(z).next)whole|=node(node(z).b).op==PatBind;
 put(v.a,whole?Strict:SubUse);}
 else if(opened(v)){put(v.a,Force);apart(v.b,true,node(v.a).ty);}
 else{
 put(v.a,Peek);
 if(fresh(v.a)){
 for(int z=v.b;z;z=node(z).next)if(node(z).c&&linear(node(v.a).ty))fail(17,v.pos);
 apart(v.b,true,node(v.a).ty);}}
 for(int z=v.b;z;z=node(z).next){role[node(z).a]=role[node(z).b]=-j;put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Is:put(v.a,Peek);put(v.b,PatUse,v.a);
 if(fresh(v.a)){
 apart(v.b,false,node(v.a).ty,true);
 if(linear(node(v.a).ty)&&(node(v.b).op==PatTuple||node(v.b).op==PatStruct))fail(17,v.pos);
 // Save the miss after evaluating the subject and before declaring the bindings.
 int p=role[j];if(p>0&&(node(p).op==If||node(p).op==While)){role[v.a]=p;role[j]=0;}}
 break;
 case LetPat:put(v.a,PatUse,j);put(v.b,node(v.a).op==PatWild?Unused:linear(node(v.b).ty)&&!onlyShown(v.b)?Force:Peek,j);if(mode(v.b)==Force||fresh(v.b))apart(v.a,false,node(v.b).ty,v.c!=0);if(v.c)role[v.b]=j;break;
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
 case Assign:if(v.c>0)rewritten|=1ull<<(v.c-1&63);if(deep&&v.c>0)rebound|=1ull<<(v.c-1&63);put(v.a,node(v.a).op==Range?BindUse:Soft,j);break;
 case Set:
 if(const int id=root(v.a);id>=0)rewritten|=1ull<<(id&63);
 for(int z=v.a;step(node(z).op)||node(z).op==Var;z=node(z).a){put(z,SubUse);if(node(z).op==Index&&!types.isArray(base(node(node(z).a).ty)))changed(v.a);}
 if(replaces(v))put(v.a,SubUse,1);
 role[v.b]=-j;put(v.b,Strict);break;
 case Return:put(v.a,Yield);break;
 case Break:{
 // The value is that of the loop, so it is used as the loop is.
 int to=v.a?loopAround(j):0,about=to?aux(to):0,m=Soft;
 if(to&&mode(to)==Yield)m=Yield;
 // A linear value moves to the new local, which then shows what it showed. See Let for a branch.
 else if(to&&mode(to)==BindUse&&node(about).op==Let&&node(about).c)m=types.isSlice(node(v.a).ty)||annotated(node(about).c-1)?BindUse:linear(node(v.a).ty)?Soft:Blend;
 else about=0;
 put(v.a,m,about);break;}
 case Continue:for(int z=v.a;z;z=node(z).next)put(z,Soft);break;
 case TaskGroup:for(int z=v.a;z;z=node(z).next)put(z,Soft,j);break;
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
 // A trailing closure leaves the method name as an unused Member in the
 // tree. The Call already assigned the receiver its use, including moves.
 if(!v.ty&&role[v.a]<0){
 const Node&call=node(-role[v.a]);
 if(call.op==Call&&call.b==v.a&&call.pos==v.pos){put(j,FieldUse);break;}}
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
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)if(items[q].flags&HardView&&within(root(lender(items[q])),c))return true;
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
 if(m==Keep&&q&&d[dest].muts&1&&(node(to).op==Var||step(node(to).op))&&root(to)>=0&&keeper(root(to))&&(annotated(root(to))||holds(*this,h->locals[root(to)].ty,true))&&(annotated(root(to))||declaresView(h->locals[root(to)].ty)||stores(up,receiver(v)?receiver(v):v.a,j))){o.viewed|=annotated(root(to));o.holder=root(to);o.creator=up;}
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
 if(node(v.a).op!=Member||id<self->count)return o;
 if(types.kind(ty)==TupleOf){o.at=j;o.holder=id;o.creator=up;return o;}
 if(!s||s->tag!=Struct)return o;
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
 // The same for what shows this local. A name of a pattern or a loop, or a second name for a local, only stands
 // for a place of another one: a view of `s` in `.Some(s)` ends when what was matched does.
 D __noinline__ bool fades(int id){
 if(dying(id))return true;
 if(kept(id)||!owning(id))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(!(items[q].flags&HardView)&&dying(root(lender(items[q]))))return true;
 return false;}
 // Whether part j of a record shows nothing itself, as its type and the text of the field say.
 D __noinline__ bool mute(int j){
 const Node&v=node(j);if(v.op!=Member||holds(*this,v.ty,true)||holds(*this,v.ty,false)||generic(v.ty))return false;
 const int q=(v.c&~Viewed)-1;Decl*s=structOf(node(v.a).ty);if(!s||q<0||q>=s->count||viewField(*s,q)||generic(s->types[q]))return false;
 const int end=q+1<s->count?s->fields[q+1]:0;
 for(int t=s->fields[q]+2;k(t)&&k(t)!='}'&&t!=end;t++)if(eq(t,"view"))return false;
 return true;}
 // Whether value z is made right there, so that the local which gets it owns it. open: part of its type is a type
 // parameter, which may stand for a view. False when that is not known.
 D __noinline__ bool madeHere(int z,bool open,int level){
 z=tail(z);const Node v=node(z);if(v.ty==Bottom)return true; // this branch gives nothing
 if(level>6)return false;
 auto parts=[&](int q){for(;q;q=node(q).next)if(!plain(node(q).ty)&&!types.isSlice(node(q).ty)&&!madeHere(q,open,level+1))return false;return true;};
 switch(v.op){
 case Build:return !open;
 case If:return v.c&&madeHere(v.b,open,level+1)&&madeHere(v.c,open,level+1);
 case Match:for(int q=v.b;q;q=node(q).next)if(!madeHere(node(q).a,open,level+1))return false;return true;
 case Propagate:return madeHere(v.a,open,level+1);
 case Move:{const int at=strip(v.a);return (node(at).op==Var||step(node(at).op))&&ownPart(at,level+1);}
 case Variant:if(v.b==2)return false;[[fallthrough]];
 case Tuple:case Vector:return parts(v.a);}
 const int f=callee(v);if(f<0)return false;
 if(d[f].tag==Enum)return parts(v.a);
 if(d[f].tag!=Fn||d[f].views>>ViewNamed)return false;
 if(!d[f].generics)return true;
 if(open||viewArgument(z))return false;
 if(!param(d[f].ret))return true;
 int q=v.pos;while(k(q)=='a'||k(q)=='.')q++; // a T that is written has no view, one that is not is what the arguments are
 return k(q)=='<'||(!receiver(v)&&parts(v.a));}
 // Whether place j belongs to a local that owns it, though other parts of that local show something: `h.v` of a record
 // with a list v and a slice s. fades() goes by the local as a whole, which may be a name for another one.
 // deep: what is asked about lies in a part of j that a pattern or a loop named.
 D __noinline__ bool ownPart(int j,int level=0,bool deep=false){
 const int id=root(j);if(level>6||id<self->count||!h->scope[id]||!owning(id))return false;
 const int all=node(j).op==Range?node(j).a:j;if(plain(node(all).ty)&&!types.isArray(node(all).ty))return false;
 bool open=false;
 for(int z=j;step(node(z).op);z=node(z).a){ // not behind a view
 const Node&v=node(z);const int of=node(v.a).ty;
 if(types.isSlice(v.op==Member?v.ty:of))return false;
 deep|=v.op==Index;if(v.op!=Member||types.kind(of)==TupleOf)continue;
 const int q=(v.c&~Viewed)-1;Decl*s=structOf(of);if(!s||q<0||q>=s->count||viewField(*s,q))return false;
 open|=deep?generic(s->types[q]):param(s->types[q]);
 // What lies in a list that is written with a `view`, as in Vec<view str>, belongs to others.
 const int end=q+1<s->count?s->fields[q+1]:0;
 if(deep)for(int t=s->fields[q]+2;k(t)&&k(t)!='}'&&t!=end;t++)if(eq(t,"view"))return false;}
 bool made=false,named=false;const bool typed=k(h->locals[id].name+1)==':'; // and without a view, see owning()
 for(int q=h->scope[id]-1;q>=0;q=items[q].next){
 const Item&i=items[q];const Node&by=node(max(i.creator,0));
 const bool given=(by.op==Let||by.op==Assign)&&by.c-1==id;
 // A second name. What a pattern or a loop names is a part of the other local.
 if(!(i.flags&HardView)){if(ownPart(lender(i),level+1,deep||!given))return true;named=true;continue;}
 // What was put in later may be a view in a list, and the type does not say so.
 if(by.op==Set||by.op==Call){if(deep&&!typed)return false;continue;}
 if(!given)return false;
 const int at=strip(by.a);if(node(at).op==Var||step(node(at).op)){if(node(by.a).op!=Move){named=true;continue;}}
 if(!madeHere(by.a,open,level+1))return false;
 made=true;}
 return !named&&(made||!deep||typed);}
 // Whether the place that an item shows ends with the function.
 D bool lapses(const Item&i){const int at=lender(i);return fades(root(at))||ownPart(at);}
 D __noinline__ bool owning(int id){return !types.isSlice(h->locals[id].ty)&&(types.isArray(h->locals[id].ty)||!plain(h->locals[id].ty))&&!annotated(id);}
 // Whether field q of struct s is written `view T`. viewField() also says so of any field from the 60th on.
 D bool spelledView(Decl&s,int q){return q>=0&&q<s.count&&eq(s.fields[q]+2,"view");}
 D Decl*structOf(int ty){if(types.kind(ty)==Instance)ty=types.a(ty);return ty>=Named&&ty<Open&&d[ty-Named].tag==Struct?&d[ty-Named]:nullptr;}
 // Whether place z is such a field. Then it is no owner, and only what it holds is shown.
 D __noinline__ bool viewSlot(int z){
 const Node&v=node(z);if(v.op!=Member)return false;
 Decl*s=structOf(node(v.a).ty);return s&&spelledView(*s,(v.c&~Viewed)-1);}
 // Whether place z is such a field or lies behind one.
 D __noinline__ bool behindView(int z){
 for(;step(node(z).op);z=node(z).a)if(viewSlot(z))return true;
 return false;}
 // Whether the value in place j goes, also as one arm of an if, into such a field of a parameter that the caller keeps.
 // fate() names no holder for that one. What it may show is checked by stays().
 D __noinline__ bool shownIn(int j){
 int up=abs(role[j]);
 for(int n=0;n<64&&((node(up).op==If&&node(up).a!=j)||(node(up).op==Block&&!node(j).next));n++){j=up;up=abs(role[j]);}
 const Node&to=node(up);if(to.op!=Set||to.b!=j)return false;
 const int id=root(to.a);return id>=0&&!keeper(id)&&viewSlot(to.a);}
 // Whether j, a name for a view, goes into a list of views that the caller keeps: `v.push(r)`. The type of the value holds
 // no view, so what the name shows is what it is a view of. filled() follows it.
 D __noinline__ bool handedOn(int j){
 const int up=abs(role[j]);const Node&v=node(up);const int dest=callee(v);
 if(dest<0||d[dest].tag==Enum||!(d[dest].muts&1))return false;
 const int q=position(up,j);if(q<=0||q>=d[dest].count||!param(d[dest].types[q]))return false;
 const int to=strip(argument(up,0)),id=node(to).op==Var||step(node(to).op)?root(to):-1;
 return id>=0&&!keeper(id)&&annotated(id)&&!holds(*this,node(j).ty,true);}
 // Pass 2, for a place stored in a value. True when it is only shown there.
 D __noinline__ bool stored(int j){
 int ty=node(j).ty,from=root(j);bool slice=types.isSlice(ty),held=false,view=node(j).op==Range||node(j).c&Viewed;
 // A record of numbers is no copy either unless it is declared one. A slot for a view shows it.
 bool numbers=!view&&plain(ty);int kind=types.kind(base(ty));
 if(numbers&&((kind&&kind!=Instance)||base(ty)<Named||copies(ty)))return false;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)held|=items[q].flags&HardView;
 if(!slice&&!view&&!held){
 // Most often an owner goes to a function that takes no views. Then nothing needs to be followed.
 Node&up=node(role[j]<0?-role[j]:0);int dest=callee(up);
 if(up.op==Move||(dest>=0&&d[dest].tag!=Enum&&!(d[dest].views&~(7ull<<ViewHeld))&&!(d[dest].muts&1)))return false;}
 Fate o=fate(j);
 // An owner in a slot for a view is shown, not moved.
 if(!o.at&&shownIn(j)){put(j,ReadUse);return true;}
 if(held&&!slice&&!view&&!o.viewed&&!o.moved&&o.at==j&&mode(j)==Keep&&handedOn(j)){put(j,ReadUse);return true;}
 if(!o.at||(!slice&&!o.viewed)||(!slice&&!view&&!held&&(o.mixed||o.moved)))return false;
 if(numbers&&!o.viewed)return false;
 int m=mode(o.at);bool direct=view||(!slice&&!held);
 // What such a name or an array shows must live as long as it does.
 if(o.holder>=0&&(mode(j)==Soft||(node(o.creator).op==Set&&node(node(o.creator).a).op==Index))){
 auto younger=[&](int id){return id>=self->count&&owning(id)&&h->locals[id].name>h->locals[o.holder].name;};
 if(direct&&younger(from))return false;
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)if(younger(root(lender(items[q]))))return false;}
 if(m==Yield){
 bool local=direct&&(dying(from)||ownPart(j)||(numbers&&!h->scope[from]&&!kept(from)&&!annotated(from)));
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)local|=(direct||items[q].flags&HardView)&&lapses(items[q]);
 if(local&&lost(j,0,direct))fail(14,node(j).pos);
 }else if(m==Soft&&o.holder<0){if(lost(j,aux(o.at),direct))fail(14,node(j).pos);}
 else if(o.holder>=0){int by=node(o.creator).op;lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0)|(by==Call?Stored:0)|(direct&&(by==Assign||by==Set)?Through:0),direct);}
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
 bool local=view&&(fades(p.root)||ownPart(j));
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&lapses(items[q]);
 if(given(j)?lost(j,aux(j),view):m==Yield?local&&lost(j,0,view):view)fail(14,x);
 return;}
 // Most places show nothing and have no item at all.
 const int first=h->scope[p.root]-1;bool carries=false;
 if(first>=0){
 bool shows=false;for(int q=first;q>=0;q=items[q].next)shows|=items[q].flags&HardView;
 carries=shows&&m!=Yield&&carrier(ty);
 Fate o{0,-1,0,false,false,false,false};if(carries){o=fate(j);carries=o.at!=0;}
 bool leaves=m==Yield||(carries&&mode(o.at)==Yield);
 if(carries&&o.holder>=0)lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0)|(node(o.creator).op==Call?Stored:0),false);
 // Returning a field or an element that is copied bit by bit gives a copy, even if its
 // record was borrowed. Explicit view results were checked above.
 if(leaves&&shows&&step(node(j).op)&&(number(ty)||ty==Bool||(ty>=Named&&copies(ty)&&bits(ty))))return;
 if(leaves&&shows)for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)if(items[q].flags&HardView&&lapses(items[q])){fail(14,x);return;}}
 if(m!=Force&&(copies(ty)||(ty>=Named&&(m==Soft||m==Yield)&&plain(ty))))return; // below Named both ask the same
 if(p.index&&m==Strict&&plain(ty))return;
 if(p.index){fail(14,x);return;}
 if(p.n)for(int q=node(j).a;q&&(step(node(q).op)||node(q).op==Var);q=node(q).a)if(marked(node(q).ty)){fail(14,x);return;}
 int ref=h->locals[p.root].ref;
 if(ref==EachFresh){fail(14,x);return;}
 if(m==Yield&&ty==Str&&handsOut(j))return;
 if(readOnly(p.root)||(ref==Each&&m==Keep&&unmoved(j))){fail(12,x);return;}
 if(m==Yield&&p.root<self->count&&self->muts>>p.root&1){fail(14,x);return;}
 if(first>=0)for(int q=h->scope[p.root]-1;q>=0;q=items[q].next){
 Item&i=items[q];int from=root(lender(i));
 if(i.flags&HardView&&(carries||ref==ScopedTask||(p.n&&mute(j))))continue;
 if(i.flags&HardView){if(m!=Yield||dying(from))fail(14,x);}
 else if(readOnly(from))fail(12,x);
 else if(from<self->count&&self->muts>>from&1)fail(14,x);
 else if(i.flags&ElementView||place(lender(i)).index)fail(14,x);}
 // Nothing can go wrong after the last use. A mut parameter must be whole again at the end.
 if(until&&until[p.root]>0&&!(p.root<self->count&&self->muts>>p.root&1)){
 int at=j;while(step(node(at).op))at=node(at).a;
 if(until[p.root]==at)return;}
 // The same place is usually moved in sibling branches.
 for(int q=n-1;q>=0&&q>=n-8;q--)if(items[q].holder==Moved){
 Place o=place(lender(items[q]));if(o.root==p.root&&o.n==p.n&&covers(o,p))return;}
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
 // Whether the name j of a pattern lies in the payload of a variant. See handedOut().
 D bool inVariant(int j){
 while(role[j]<0){j=-role[j];int op=node(j).op;if(op==PatVariant)return true;if(op<PatBind||op>PatField)break;}
 return false;}
 bool split; // the linear parts of some payload are debts of their own, see handedOut()
 // Blood uses a value up that a pattern takes apart when one of the names is given away whole, on whatever path. Only
 // then may the linear parts of its payloads be paid one by one. Each pass goes over the nodes, or the locals, once.
 D __noinline__ void handedOut(){
 constexpr int Used=Handed; // in the op of the value
 for(int j=h->nn;j>0;j--){ // a name comes after the pattern that binds it
 const Node&v=node(j);const int op=v.op&~Used,m=mode(j);if((op!=Var&&op!=PatBind&&op!=PatField)||v.b<=0)continue;
 int&list=h->scope[v.b-1]; // negative: given away
 if(op!=Var){if(list<0&&m==PatUse)node(aux(j)).op|=Used;}
 else if(list>=0&&(m==Strict||m==Keep||m==Soft||m==Force||m==BindUse||(m==Yield&&!(self->views>>ViewResult)))&&!copies(v.ty))list=~list;}
 for(int id=0;id<h->nl;id++)if(h->scope[id]<0)h->scope[id]=~h->scope[id];
 for(int q=0;q<n;q++)if(const Item&i=items[q];i.holder==Owed&&i.flags&Whole&&i.next>0&&!(node(aux(i.place)).op&Used))fail(17,node(i.place).pos);
 for(int j=1;j<=h->nn;j++)if((node(j).op==PatBind||node(j).op==PatField)&&mode(j)==PatUse)node(aux(j)).op&=~Used;}
 D void bindPattern(int j,int id){
 int about=aux(j),at=about,creator=j;
 if(node(at).op==LetPat||node(at).op==ForIn){creator=node(at).op==LetPat?at:node(at).b;at=node(at).b;}
 int flags=node(about).op==ForIn?ElementView:0;
 bool taken=node(at).op==Move||mode(at)==Force;if(flags&&node(at).op==Mut)flags|=Lent;at=strip(at);
 while(node(at).op==Propagate||node(at).op==Default)at=strip(node(at).a);
 // A let-else binding is created only after the failing branch has left.
 if(root(at)<0&&viewPart(j,at)){shown(at,id,creator);return;}
 if(int ty=h->locals[id].ty;root(at)<0&&ty>=Named&&(step(node(at).op)||node(at).op==Call)&&holds(*this,ty,true))shown(at,id,creator);
 if(taken||root(at)<0){if(linear(h->locals[id].ty)){
 if(!viewName(j)){
 int from=node(about).op==LetPat?about:j;
 const int was=n;owe(j,from,h->locals[id].ty);
 if(inVariant(j))for(int q=was;q<n;q++){items[q].flags|=Whole;split|=items[q].next>0;}}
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
 // Bound the quadratic duplicate checks separately from the node budget.
 // A short caller may have very little scratch even for a large call graph.
 static constexpr int MaxAsks=512;
 D void fullList(int capacity){if(capacity<MaxAsks)small();}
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
 // After a large successful walk keep its answers for this caller only.
 // The table occupies the last ops of unused IR, above all flow frames.
 // Replacing a colliding entry only loses a hit. Compare every path step,
 // including the wildcard for an indexed element, before trusting a hit.
 static constexpr int ProofSlots=512;
 bool proofs=false;
 D bool proof(Op*table,const Ask&w,bool save){
 U key=1;
 for(int j=0;j<w.n;j++){
 int field=w.part[j];if(field< -1||field>254)return false;
 key=(key<<8)|unsigned(field+1);}
 unsigned hash=unsigned(w.decl)+31u*w.param+unsigned((key*11400714819323198485ull)>>55);
 Op&slot=table[hash&(ProofSlots-1)];
 if(save){slot={w.decl,w.param,key};return true;}
 return slot.op==w.decl&&slot.a==w.param&&slot.val==key;}
 D __noinline__ void remember(Ask*list,int count){
 if(h->ops-h->no<ProofSlots){small();return;}
 Op*table=h->ir+h->ops-ProofSlots;
 if(!proofs){
 if(frames){
 if((char*)(list+count)>(char*)table){small();return;}
 depth=((char*)table-(char*)frames)/sizeof(Frame);}
 for(int i=0;i<ProofSlots;i++)table[i].op=-1;
 proofs=true;}
 // Put the initial questions in last, so repeated calls hit even if
 // their callees hash to the same slots.
 while(count)proof(table,list[--count],true);}
 bool slicewise=false; // writes() is asked about what lies behind a slice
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
 if(n>=room){fullList(room);yes=true;}else list[n++]=a;};
 for(int at=0;at<n&&!yes;at++){
 Ask w=list[at],rest;
 if(proofs&&proof(mine->ir+mine->ops-ProofSlots,w,false))continue;
 Decl&f=d[w.decl];h=Job::f+w.decl;
 if(f.tag!=Fn||f.intrinsic||!f.body||w.decl==r->entry||h->nn<=0||((!w.n||w.part[0]<0)&&(keeps()||w.decl<Job::base))||
 (walked+=h->nn)>1<<18){yes=true;break;}
 int open=0; // places behind a `mut` that no argument accounts for yet
 // For reached(): the slice in another local of that body, which changes the same memory.
 U may=0;bool asked=false;
 auto named=[&](int z){
 const int id=under(z);if(!slicewise||id<f.count||id>=h->nl)return false;
 if(const int ty=base(h->locals[id].ty);number(ty)||ty==Bool)return false;
 if(!asked){may=heirs(w.param);asked=true;}
 return may>>(id&63)&1&&origin(id,w.param,0)>=0;};
 for(int j=1;j<=h->nn&&!yes;j++){
 Node v=node(j);v.op&=~Handed;
 if(slicewise){
 if(v.op==Set){
 bool inside=false;for(int z=v.a;step(node(z).op&~Handed);z=node(z).a)inside|=(node(z).op&~Handed)!=Member;
 yes=inside&&named(v.a);}
 else if(v.op==Mut)yes=named(v.a);
 else if(v.op==Call){const int c=callee(v),recv=receiver(v);yes=recv&&c>=0&&(d[c].muts|d[c].moves)&1&&named(recv);}
 if(yes)break;}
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
 h=mine;
 // Until the whole search succeeds a back edge can still reach a write.
 if(!yes&&n>=64&&!r->error)remember(list,n);
 return yes;}
 // Which parameter argument z of call j is for, or -1. `T.f(x)` names a type before the dot.
 D int position(int j,int z){
 int recv=receiver(node(j)),q=recv?1:0;if(z==recv&&recv)return 0;
 for(int o=node(j).a;o;o=node(o).next,q++)if(o==z)return q;
 return -1;}
 // Whether the body that call j runs reads only numbers and values of their own from argument z, so that neither its
 // result nor another argument can show it. False when that is not known.
 D __noinline__ bool onlyRead(int j,int z){
 const int c=callee(node(j)),q=position(j,z);if(c<0||q<0||d[c].tag!=Fn)return false;
 // Blood takes a slice, a str and whatever owns a list for shown by their type alone, read or not.
 if(const int ty=base(node(z).ty);types.isSlice(ty)||ty==Str||!plain(ty))return false;
 if(!exact){doubt=true;return false;}
 // The library can make a slice from an address, which it reads as a number.
 if(d[c].intrinsic||!d[c].body||c==r->entry||c<Job::base||(keeps()&&d[c].space))return false;
 Function*mine=h;h=Job::f+c;bool yes=h->nn>0&&(walked+=h->nn)<=1<<18;
 for(int i=1;i<=h->nn&&yes;i++){
 if((node(i).op&~Handed)!=Var||node(i).b-1!=q)continue;
 int top=i;
 // What a place is a step of comes soon after it. Missing that only makes the part larger.
 // A number has no parts. The label in `V { n: t.b }` is a Member node too, and has no type.
 auto count=[&]{const int ty=node(top).ty;return number(ty)||ty==Bool;};
 for(int y=i+1;y<=h->nn&&y<=top+64&&!count();y++)if(node(y).a==top&&step(node(y).op&~Handed))top=y;
 if(!count())yes=lentOnly(top);}
 h=mine;return yes;}
 // The same for one place at in the tree h: it is written, or lent to a call that gives nothing of it back.
 D __noinline__ bool lentOnly(int at){
 const int end=min(h->nn,at+512);walked+=end-at;
 for(int q=at+1;q<=end;q++){
 const Node&v=node(q);const int op=v.op&~Handed;
 if(op==Mut&&v.a==at){at=q;continue;}
 if(op==Set&&v.a==at)return true;
 if(op!=Call)continue;
 bool mine=v.b==at;for(int z=v.a;z&&!mine;z=node(z).next)mine=z==at;
 if(!mine)continue;
 const int c=v.b!=-1?v.c-1:-1;const bool counts=number(v.ty)||v.ty==Bool||v.ty==Unit;
 if(c<0)return v.b==at&&counts;
 // A method whose tree is at work in another worker has its mark in op, so the receiver is asked for by hand.
 int n=1,k=0,y=1;for(int z=v.a;z;z=node(z).next,n++)if(z==at)k=y=n;
 const bool method=v.b>0&&n==d[c].count;if(v.b==at){if(!method)return false;k=0;}else if(!method)k=y-1;
 if(d[c].tag!=Fn||k>62||d[c].moves>>k&1||d[c].muts&~(1ull<<k))return false;
 return counts||(!(d[c].views>>ViewHeld&7)&&!holds(*this,v.ty,true)&&!generic(v.ty));}
 return false;}
 // Whether argument z names a slice, and is not one cut from a list for this call: such a list stays lent to be written.
 D bool sliceName(int z){const Node&v=node(strip(z));return v.op!=Range&&types.isSlice(v.ty);}
 // Whether what call j returns may only be read, although it shows an argument lent to change. In Blood that is so unless
 // the body gets it from a call that hands out a slice to write, like v.view_of_mut(). False when that is not known.
 D __noinline__ bool readBack(int j){
 int todo[16]={callee(node(j))},n=1;
 if(todo[0]<0||d[todo[0]].tag!=Fn)return false;
 if(!exact){doubt=true;return false;}
 Function*mine=h;bool yes=true;
 for(int at=0;at<n&&yes;at++){
 const int c=todo[at];
 if(d[c].tag!=Fn||d[c].intrinsic||!d[c].body||c==r->entry){yes=false;break;}
 h=Job::f+c;if(h->nn<=0||(backs+=h->nn)>1<<18){yes=false;break;}
 for(int i=1;i<=h->nn&&yes;i++){
 const Node&v=node(i);const int op=v.op&~Handed;
 if(op==ForIn&&(node(v.b).op&~Handed)==Mut){yes=false;break;}
 if((op!=Call&&op!=CallOf)||number(v.ty)||v.ty==Bool||v.ty==Unit)continue;
 const int to=op==Call&&v.b!=-1?v.c-1:-1;if(to<0){yes=false;break;}
 const Decl&f=d[to];if(f.tag==Enum||(!(f.views>>ViewHeld&7)&&!holds(*this,v.ty,true)&&!generic(v.ty)))continue;
 if(f.intrinsic){ // one that only gets numbers makes a slice from an address
 bool from=false;for(int q=0;q<f.count;q++)from|=f.types[q]>=Named;
 yes=!f.muts&&from;continue;}
 int q=0;while(q<n&&todo[q]!=to)q++;
 if(q==16)yes=false;else if(q==n)todo[n++]=to;}}
 h=mine;return yes;}
 // The local of the tree h in which place j lies, or -1.
 D int under(int j){
 for(;;j=node(j).a){const int op=node(j).op&~Handed;if(op==Var)return node(j).b-1;if(op!=Mut&&op!=Move&&!step(op))return -1;}}
 // Whether the body that call j runs may put a slice that argument z shows into its argument to. Both are records with plain
 // [T] fields, of which Blood goes by what the body does. True when that is not known.
 D __noinline__ bool stores(int j,int to,int z){
 struct{int c,k,q;}todo[12]={{callee(node(j)),position(j,to),position(j,z)}};int n=1;
 if(!exact){doubt=true;return true;}
 // A mut slice shows other data only once it is given another value as a whole. Native code can not do that, and what the
 // library does with T leaves its items what they were. Raw addresses only matter to a record.
 bool row=false;
 auto shows=[&](int ty){return types.isSlice(ty)||(!row&&holds(*this,ty,true));};
 Function*mine=h;bool yes=false;
 for(int at=0;at<n&&!yes;at++){
 const int c=todo[at].c,k=todo[at].k,q=todo[at].q;
 if(c<0||k<0||q<0||d[c].tag!=Fn||c==r->entry){yes=true;break;}
 const bool library=c<Job::base||(keeps()&&d[c].space),native=d[c].intrinsic||!d[c].body,slice=types.isSlice(d[c].types[k]);
 if(!slice&&(native||library)){yes=true;break;}
 row=slice&&library;if(slice&&native)continue;
 h=Job::f+c;if(h->nn<=0||(walked+=2*h->nn)>1<<18){yes=true;break;}
 int lent=0; // places of the target that are given away to change, less those that a call gets
 for(int i=1;i<=h->nn&&!yes;i++){
 const Node&v=node(i);const int op=v.op&~Handed;
 if(op==Set)yes=under(v.a)==k&&shows(node(v.a).ty);
 else if(op==Assign){const int from=under(v.a);yes=v.c-1==k&&from!=k&&(from<0||from>=d[c].count||from==q);} // `a = a[1..]` stays at home
 else if(op==Mut)lent+=under(i)==k&&shows(node(v.a).ty);
 else if(op==Call){
 const int f=v.b!=-1?v.c-1:-1;int count=1;for(int y=v.a;y;y=node(y).next)count++;
 const bool method=f>=0&&v.b>0&&count==d[f].count;
 int a=0;for(int y=method?v.b:v.a;y&&!yes;y=y==v.b&&method?v.a:node(y).next,a++){
 if(under(y)!=k||!shows(node(strip(y)).ty))continue;
 if(f>=0&&!(d[f].muts>>min(a,63)&1))continue;
 if((node(y).op&~Handed)==Mut)lent--;
 if(f<0){if(row)continue;yes=true;break;}
 int o=0;for(int w=method?v.b:v.a;w&&!yes;w=w==v.b&&method?v.a:node(w).next,o++){
 if(w==y||!shows(node(strip(w)).ty))continue;
 if(under(w)!=q){yes=under(w)!=k;continue;}
 bool seen=false;for(int e=0;e<n;e++)seen|=todo[e].c==f&&todo[e].k==a&&todo[e].q==o;
 if(seen)continue;
 if(n==12)yes=true;else{todo[n].c=f;todo[n].k=a;todo[n++].q=o;}}}}}
 yes|=lent>0;}
 h=mine;return yes;}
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
 if(n>=room){fullList(room);n=-1;break;}
 Ask&a=list[n++];a={c,to,0,{}};for(int q=lent.n;q<deep&&a.n<6;q++)a.part[a.n++]=whole[q];}
 h=mine;return n;}
 // Space for a list of them: behind the last item, later behind the last frame.
 D Ask*asks(int&room){
 char*from=frames?(char*)(frames+top):(char*)(items+n),*to=frames?(char*)(frames+depth):(char*)(items+this->room);
 room=min(to-from,(long)(MaxAsks*sizeof(Ask)))/(int)sizeof(Ask);if(room<1)small();return (Ask*)from;}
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
 // Whether place z lies in its local itself: only fields on the way, and none declared as a view. 2 when a record on
 // the way is a part of a tuple or has a type parameter as its type: then only what was put there tells.
 D __noinline__ int inLocal(int z){
 int how=1;
 for(;step(node(z).op);z=node(z).a){
 int of=base(node(node(z).a).ty),q=(node(z).c&~Viewed)-1,kind=types.kind(of);const bool record=node(z).ty>=Named;
 if(node(z).op!=Member||q<0)return 0;
 if(kind==TupleOf){if(record)how=2;continue;}
 if(kind==Instance)of=types.a(of);else if(kind)return 0;
 if(of<Named||of>=Open||d[of-Named].tag!=Struct||viewField(d[of-Named],q))return 0;
 if(record&&param(d[of-Named].types[q]))how=2;}
 return root(z)>=self->count&&!annotated(root(z))?how:0;}
 // Whether a local got value z as a record of its own. Any other may stand for a record elsewhere, as what a
 // function returns as `view R` does. at: the place whose loan is asked about. deep: so must its parts be.
 D __noinline__ bool madeValue(int z,int at,int level,bool deep){
 if(level>6)return false;
 z=tail(strip(z));const Node&v=node(z);
 if(v.op==If)return madeValue(v.b,at,level+1,deep)&&madeValue(v.c,at,level+1,deep);
 if(v.op==Match){for(int q=v.b;q;q=node(q).next)if(!madeValue(node(q).a,at,level+1,deep))return false;return true;}
 auto part=[&](int q){return node(q).ty<Named||types.isSlice(node(q).ty)||madeValue(q,at,level+1,true);};
 // A number behind a field that is written as a view is no part of the local, see inLocal().
 if(v.op==Build){
 int of=types.kind(v.ty)==Instance?types.a(v.ty):v.ty;Decl*s=of>=Named&&of<Open&&d[of-Named].tag==Struct?&d[of-Named]:nullptr;
 if(deep)for(int q=v.a;q;q=node(q).next){
 if(int k=s?memberOf(*this,*s,node(q).pos):-1;k>=0&&viewField(*s,k))continue;
 if(!part(node(q).a))return false;}return !deep||!v.b||part(v.b);}
 if(v.op==Tuple||v.op==Vector){if(deep)for(int q=v.a;q;q=node(q).next)if(!part(q))return false;return true;}
 if(v.op==Call){
 int f=callee(v);if(f<0||d[f].tag==Enum||d[f].views>>ViewNamed)return false;
 // What a generic call was given may come back.
 if(passes(z)){
 const bool sight=viewArgument(z);int q=0;
 // The place itself gives a copy of it, or what it has in a row. With a `view` as type argument it is shown.
 auto given=[&](int y){
 if(!generic(d[f].types[q++]))return true;
 int o=tail(strip(y));if((node(o).op==Var||step(node(o).op))&&root(o)==root(at))return !sight;
 return types.isSlice(node(o).ty)&&types.elem(node(o).ty)>=Named?madeValue(o,at,level+1,true):part(o);};
 if(int y=receiver(v);y&&!given(y))return false;
 for(int y=v.a;y;y=node(y).next)if(!given(y))return false;}
 return true;}
 if((v.op!=Var&&!step(v.op))||root(z)<0)return false;
 int in=inLocal(z);if(!in)return false;
 bool any=false;
 for(int q=h->scope[root(z)]-1;q>=0;q=items[q].next)if(root(lender(items[q]))==root(at)){
 if(!madeHolder(items[q],level+1,deep||in==2))return false;any=true;}
 return any||(deep&&root(z)!=root(at));}
 D bool madeHolder(const Item&i,int level,bool deep){
 const Node&by=node(max(i.creator,0));
 if(!(i.flags&HardView))return false;
 if(by.op==Let||by.op==Assign)return madeValue(by.a,i.place,level,deep);
 if(by.op==Set)return madeValue(by.b,i.place,level,deep);
 if(by.op!=LetPat||node(by.b).op!=Tuple)return false;
 return madeValue(by.b,i.place,level,true);}
 // Which of the items w, all of the local in place j, reading j does not go through: j is a number that lies in the
 // local itself, beside what shows something.
 D __noinline__ U beside(int j,U w){
 int ty=node(j).ty,in=node(j).op==Member&&(number(ty)||ty==Bool)?inLocal(j):0;if(!in)return 0;
 U out=0;for(;w;w&=w-1)if(madeHolder(item(__ffsll(w)-1),0,in==2))out|=w&-w;
 return out;}
 // Which of the items w a call leaves alone, when place j is lent to it.
 D __noinline__ U spared(int j,const Place&p,U w,const Place*seen=nullptr){
 int z=node(j+1).op==Mut&&node(j+1).a==j?j+1:j,call=-role[z];U out=0;
 if(call<=0||node(call).op!=Call||(exact&&enclosed(j)))return 0;
 for(;w;w&=w-1)if(spares(call,z,p,seen?*seen:e[__ffsll(w)-1].place)){out|=w&-w;}else if(!exact)break;
 return out;}
 // Whether call j makes a list that is then given as a slice: what it shows is its own.
 // A result that is written T has the type of the argument for it, as the list in `same<Vec<u64>>(move v)`.
 D __noinline__ bool listed(int j){
 if(!types.isSlice(node(j).ty))return false;
 const Decl&f=d[callee(node(j))];const int ret=base(f.ret);if(types.isSlice(ret)||f.views>>ViewNamed&1)return false;
 if(!param(ret))return true;
 int q=0;for(int z=argument(j,0);z;z=argument(j,z),q++)if(f.types[q]==ret)return !types.isSlice(node(z).ty);
 return false;}
 // Whether call j returns something that may show what it was lent.
 D bool lends(int j){int c=callee(node(j));return c>=0&&d[c].tag!=Enum&&(d[c].views>>ViewHeld||(node(j).ty>=Named&&holds(*this,node(j).ty,true)&&!listed(j)));}
 // The type parameters that occur in ty, as bits, those from the 32nd on as one. All when ty is too large to tell.
 D __noinline__ unsigned params(int ty){
 int todo[16],n=1;todo[0]=ty;unsigned out=0;
 for(int steps=0;n;steps++){
 int q=todo[--n];if(param(q)){out|=1u<<min(q-Param,31);continue;}
 if(q<Composite)continue;
 if(steps>=64||n>14)return ~0u;
 int kind=types.kind(q);todo[n++]=types.a(q);if(kind!=ArrayOf&&kind!=SimdOf)todo[n++]=types.b(q);}
 return out;}
 // Whether a type parameter occurs in ty. True also when ty is too large to tell.
 D __noinline__ bool generic(int ty){
 int todo[16],n=1;todo[0]=ty;
 for(int steps=0;n;steps++){
 int q=todo[--n];if(param(q))return true;
 if(q<Composite)continue;
 if(steps>=64||n>14)return true;
 int kind=types.kind(q);todo[n++]=types.a(q);if(kind!=ArrayOf&&kind!=SimdOf)todo[n++]=types.b(q);}
 return false;}
 // Whether a result of call j can point into a value of type ty: a [T] into what stores T in a row, a str
 // and a [u8] into what has bytes, a `view R` into what has an R. True when that is not known: a generic body is
 // checked once, and its own T can be anything.
 D bool pointsInto(int j,int ty){return reaches(node(j).ty,d[callee(node(j))].views>>ViewNamed&1,ty);}
 // The slices in a record of type ty, such as a cursor { src: [u8], at: u64 }, in which a slice of elem can lie that
 // the record gave out: a bit for each of the first three. 8: it lies behind a view, where nothing is written. 0: it may
 // lie in the record itself, or that is not known. With p, adds the path to what lies in slice number which to p.
 D __noinline__ int slices(int ty,int elem,int which=0,Place*p=nullptr){
 struct{int ty,deep;U path;}todo[8];int n=0,seen=0,found=0;todo[n++]={ty,0,0};
 for(int steps=0;n;steps++){
 const auto at=todo[--n];const int q=base(at.ty);
 if(types.isSlice(q)){
 if(p&&seen==which){
 for(int z=at.deep;z-->0;)if(p->n<6)p->part[p->n++]=at.path>>10*z&1023;
 if(p->n<6)p->part[p->n++]=-1;
 return 1;}
 if(const int of=base(types.elem(q));!p&&(of==elem||of>=Named)){if(seen>2)return 0;found|=1<<seen;}
 seen++;continue;}
 if(flat(*this,q))continue;
 const Decl*s=q>=Named&&q<Open?&d[q-Named]:nullptr;
 if(steps==32||!s||s->tag!=Struct||s->generics||s->count>1000||at.deep==4)return 0;
 for(int z=0;z<s->count;z++)if(const int t=base(s->types[z]);!viewField(*s,z)&&(types.isSlice(t)||!flat(*this,t))){
 if(n==8)return 0;
 todo[n++]={t,at.deep+1,at.path<<10|(z+1)};}}
 return p?0:found?found:8;}
 // The same for the slice that call j returns, or the one in its Option, and the record of type ty that it got. Then
 // the next call may change the record.
 D int behindOnly(int j,int ty){
 int got=node(j).ty;while(types.kind(got)==OptionOf)got=types.a(got);
 return types.isSlice(got)?slices(ty,base(types.elem(got))):0;}
 // The same for any value of type `from`. named: it is written as a view.
 D bool reaches(int from,bool named,int ty){return exactly(from,named,ty)||(!(named&&hollow(ty,from))&&reachesAll(from,named,ty));}
 // Whether ty is a generic record with nothing but numbers in it, such as a handle. No view of anything else lies in it.
 D __noinline__ bool hollow(int ty,int from){
 ty=base(ty);if(types.kind(ty)!=Instance)return false;
 from=base(from);if(from<Named||param(from)||from==ty||(types.kind(from)==Instance&&types.a(from)==types.a(ty)))return false;
 const Decl*s=structOf(ty);if(!s||s->count>16)return false;
 for(int q=0;q<s->count;q++)if(const int t=base(s->types[q]);(!number(t)&&t!=Bool)||viewField(*s,q))return false;
 return true;}
 // The two most common reasons for a yes, without the lists below: a view of a record, or a record with a field that is one.
 D __noinline__ bool exactly(int from,bool named,int ty){
 ty=base(ty);from=base(from);if(ty<Named||ty>=Open||from<Named||from>=Open)return false;
 if(named&&from==ty)return true;
 const Decl&s=d[from-Named];if(s.tag!=Struct)return false;
 for(int z=0;z<s.count&&z<8;z++)if(viewField(s,z)&&base(s.types[z])==ty)return true;
 return false;}
 D __noinline__ bool reachesAll(int from,bool named,int ty){
 ty=base(ty);if(ty<Named&&ty!=Str)return param(ty);
 // A part of generic record number `in` of the list is written with the parameters of that record. -1: of no record.
 // sight: written as a view, or inside of what is, as it does not say which part of an Option or a tuple is one.
 struct Part{int ty,in;bool sight;}seen[96],want[8];int n=0,low=0,wants=0;bool unknown=false;
 auto plainly=[&](Part q){
 while(param(q.ty)&&q.in>=0)q={typeArgument(seen[q.in].ty,q.ty-Param),seen[q.in].in,q.sight};
 q.ty=base(q.ty);if(!generic(q.ty))q.in=-1;
 return q;};
 // Two composite types of different records are compared by their parts. An answer that takes too long is yes.
 auto same=[&](Part a,Part b){
 if(a.ty<Composite||b.ty<Composite)return a.ty==b.ty;
 if(types.kind(a.ty)!=types.kind(b.ty))return false;
 if(a.ty==b.ty&&a.in==b.in)return true;
 if(!generic(a.ty)&&!generic(b.ty))return false;
 if(types.kind(a.ty)!=Instance)return true;
 if(types.a(a.ty)!=types.a(b.ty))return false;
 for(int y=types.b(a.ty),z=types.b(b.ty);y&&z;y=types.b(y),z=types.b(z)){
 Part c=plainly({types.a(y),a.in,false}),e=plainly({types.a(z),b.in,false});
 if(c.ty!=e.ty&&(c.ty<Composite||e.ty<Composite))return false;}
 return true;};
 auto add=[&](Part q){
 q=plainly(q);if(q.ty<Named){unknown|=param(q.ty)!=0;return;}
 for(int i=low;i<n;i++)if(seen[i].ty==q.ty&&seen[i].in==q.in&&seen[i].sight==q.sight)return;
 // A generic record that contains itself would come back under another number each time.
 if(types.kind(q.ty)==Instance)for(int i=low;i<n;i++)if(types.kind(seen[i].ty)==Instance&&types.a(seen[i].ty)==types.a(q.ty)&&seen[i].sight==q.sight){
 bool again=true;
 for(int y=types.b(q.ty),z=types.b(seen[i].ty);y&&z&&again;y=types.b(y),z=types.b(z)){
 Part c=plainly({types.a(y),q.in,false}),e=plainly({types.a(z),seen[i].in,false});again=c.ty==e.ty&&c.in==e.in;}
 if(again)return;}
 if(n<96)seen[n++]=q;else unknown=true;};
 auto wish=[&](Part q){
 q=plainly(q);if(q.ty==Str)q.ty=Byte;
 for(int i=0;i<wants;i++)if(want[i].ty==q.ty&&want[i].in==q.in)return;
 if(param(q.ty)||wants==8){unknown=true;return;}
 want[wants++]=q;};
 auto meets=[&](Part q){if(q.ty==Str)q.ty=Byte;for(int i=0;i<wants;i++)if(same(want[i],q))return true;return false;};
 // The parts of entry i: first what the result may point to, then what the argument has.
 bool lent=false;
 auto part=[&](Part q,bool row){ // row: it lies in a row, so a [T] can show it
 q=plainly(q);
 if(!lent){if(q.sight)wish(q);add(q);return false;}
 if((row||q.ty==Str||q.ty>=Named)&&meets(q))return true;
 if(param(q.ty))return true;
 add(q);return false;};
 auto walk=[&](){
 for(int i=low;i<n&&!unknown;i++){
 int q=seen[i].ty,in=seen[i].in,kind=types.kind(q);const bool sight=seen[i].sight;
 if(kind==TupleOf||kind==Instance){for(int z=kind==TupleOf?types.a(q):types.b(q);z;z=types.b(z))if(part({types.a(z),in,sight},kind==Instance))return true;}
 else if(kind==OptionOf||kind==ResultOf){if(part({types.a(q),in,sight},false)||(kind==ResultOf&&part({types.b(q),in,sight},false)))return true;}
 else if(kind==SliceOf||kind==ArrayOf||kind==SimdOf||kind==BufOf){if(part({types.a(q),in,kind==SliceOf||sight},true))return true;}
 else if(kind)return true;
 int own=kind==Instance?i:-1;if(own>=0)q=types.a(q);
 if((!kind||own>=0)&&q<Named+r->nf){
 Decl&s=d[q-Named];int parts=s.tag==Struct?s.count:s.tag==Enum?s.arity:s.tag==Refined?1:0;
 for(int z=0;z<parts;z++)if(part({s.tag==Enum?s.params[z]:s.types[z],own,s.tag==Enum?s.views!=0:s.tag==Struct&&viewField(s,z)},false))return true;}}
 return unknown;};
 Part ret{base(from),-1,named};
 if(named&&types.kind(ret.ty)!=SliceOf)wish(ret);
 add(ret);if(walk())return true;
 lent=true;low=n;
 if(ty==Str)return meets({Byte,-1,false});
 if(meets({ty,-1,false}))return true;
 add({ty,-1,false});return walk();}
 // Whether a value of type ty has an array in itself, not behind a slice or in a list. It lies where the value
 // does, so a slice of it ends with that, though such a record may be copied bit by bit.
 D __noinline__ bool rows(int ty){
 int seen[24],n=0;bool full=false;
 auto add=[&](int q){
 q=base(q);if(q<Named)return;
 for(int i=0;i<n;i++)if(seen[i]==q)return;
 if(n<24)seen[n++]=q;else full=true;};
 add(ty);
 for(int i=0;i<n;i++){
 int q=seen[i],kind=types.kind(q);if(kind==ArrayOf)return true;
 if(kind==TupleOf||kind==Instance)for(int z=kind==TupleOf?types.a(q):types.b(q);z;z=types.b(z))add(types.a(z));
 else if(kind==OptionOf||kind==ResultOf){add(types.a(q));if(kind==ResultOf)add(types.b(q));}
 else if(kind)continue;
 if(kind==Instance)q=types.a(q);
 if((kind&&kind!=Instance)||q>=Named+r->nf)continue;
 Decl&s=d[q-Named];int parts=s.tag==Struct?s.count:s.tag==Enum?s.arity:s.tag==Refined?1:0;
 for(int z=0;z<parts;z++)add(s.tag==Enum?s.params[z]:s.types[z]);}
 return full;}
 // Whether call j may return a value it was given: its result is written with a type parameter. That value still
 // shows what it did, though the type of the result has no view in it, as in `same<view R>(x)`. One that was only
 // lent can come back as well, since a view is Copy.
 D bool passes(int j){int c=callee(node(j));return c>=0&&d[c].tag!=Enum&&d[c].generics&&(node(j).ty>=Named||node(j).ty==Str)&&generic(d[c].ret);}
 // Whether the type arguments written for call j have a `view`. Then a record given for a T is itself shown.
 D __noinline__ bool viewArgument(int j){
 int q=node(j).pos,n=0;while(k(q)=='a'||k(q)=='.')q++;
 if(k(q)!='<')return false;
 for(;k(q)&&!(k(q)=='('&&k(q-1)=='>');q++)if(eq(q,W("view"))||++n==64)return true;
 return false;}
 // Whether ty is a slice, an array or a Vec of numbers. Nothing in it can show anything.
 D __noinline__ bool numbered(int ty){
 bool list=false;
 for(int n=0;n<8;n++){
 const int k=types.kind(ty=base(ty));
 if((k==SliceOf&&!n)||k==ArrayOf)ty=types.a(ty); // a slice in a list does show something
 else if(const int of=vecElement(*this,ty))ty=of;
 else break;
 list=true;}
 return list&&ty<Named&&ty!=Str&&!param(ty);}
 // The type of what lies in a slice, an array or a Vec, or 0.
 D int rowOf(int ty){ty=base(ty);const int k=types.kind(ty);return k==SliceOf||k==ArrayOf?base(types.a(ty)):base(vecElement(*this,ty));}
 // Whether value z may come out of a list of views, like a Vec<view str>. Its type does not say so, as it is that of a
 // Vec<str>: the list is written with a `view`, comes from a call that is, or already shows something.
 D __noinline__ bool viewRow(int z){
 int todo[8],n=1,done=0;todo[0]=z; // and the values of the lets of slices, each once
 auto row=[&](int id){
 int ty=base(h->locals[id].ty);const bool slice=types.isSlice(ty);if(slice)ty=base(types.a(ty));
 if(holds(*this,ty,true))return true;
 if(!slice&&types.kind(ty)!=Instance&&types.kind(ty)!=ArrayOf)return false;
 if(annotated(id))return true;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(items[q].flags&HardView){
 if(!slice)return true;
 // A slice always shows something: its list. Whether that one is of views, the value that the slice was given tells.
 const int by=items[q].creator;const Node&v=node(by);if((v.op!=Let&&v.op!=Assign)||v.c-1!=id)return true;
 bool known=false;for(int i=0;i<n;i++)known|=todo[i]==v.a;
 if(known)continue;
 if(n==8)return true;
 todo[n++]=v.a;}
 return false;};
 for(;done<n;done++)for(int at=todo[done],j=first(at);j<=at;j++){
 const Node&v=node(j);
 if(v.op==Call){if(const int c=callee(v);c<0||(d[c].views>>ViewHeld&&types.kind(base(v.ty))==Instance))return true;}
 else if(v.op==CallOf||v.op==Closure||v.op==Vector)return true;
 else if(v.op==Var){
 const int id=root(j);if(id<0)continue;
 if(row(id))return true;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(const int of=root(lender(items[q]));of>=0&&row(of))return true;}}
 return false;}
 // Whether z is a slot behind a local slice, or one that a loop over a list names to change it, whose values own all
 // they have. What a call takes out of it then shows nothing, though the name shows its list. Not when a list is
 // written with a `view`, as a Vec<view R> has the type of a Vec<R>, or when the list itself already shows something.
 D __noinline__ bool ownSlot(int z){
 z=strip(z);const int from=root(z);
 if(from<0||view(z)||behindView(z)||holds(*this,node(z).ty,true))return false;
 auto named=[&](int id){return h->locals[id].ref==ByAddress&&id>=self->count&&h->scope[id];};
 if(!named(from)&&(!step(node(z).op)||!types.isSlice(h->locals[from].ty)))return false;
 int todo[8],open=0;todo[open++]=from;
 for(int steps=0;open;steps++){
 const int id=todo[--open],ty=h->locals[id].ty;const bool slice=types.isSlice(ty),lent=named(id);
 if(steps==16||annotated(id)||holds(*this,slice?types.a(base(ty)):ty,true))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(lent||items[q].flags&HardView){
 const int of=root(lender(items[q]));if((!slice&&!lent)||of<0||open==8)return false;
 todo[open++]=of;}}
 return true;}
 // What value j, a call that lends or a part of its result, shows of its arguments: local id now shows it too, or
 // with -1 it is the value of closure or worker c, or of the function for c=0, and may show nothing that ends there.
 // An argument that is itself such a call, a choice or a value made here is followed to the places in it.
 bool sighted=false; // with target: the value fills a field written as a view, so an owner is shown there and not moved
 int target=-1; // for shown() without a local: the parameter that keeps the value, or -1 for a result. See leaks()
 D __noinline__ void shown(int j,int id,int creator,int flags=0,int c=0){
 if(id>=0&&(number(h->locals[id].ty)||h->locals[id].ty==Bool))return; // a copy
 const int keeper=id<0?target:-1;
 auto fits=[&](int ty){return keeper<0||reaches(h->locals[keeper].ty,annotated(keeper),ty);};
 constexpr int Part=1,Change=2,Inner=4,Free=8,Temp=16,Row=32,List=64,Fields=128,Choice=256,Also=512,Args=1024,Inside=2048,Out=4096,Kept=8192; // Kept: as Change, but what comes back is only read, see readBack(). Inside: of a lent list only what is in it may come back, not the list. Also: lent, and a generic call may return it as well: Part|Free beside what the rest says. Args: an argument, and every one after it. Out: taken out of a place lent to change, so what the place shows but not where it lies.
 // Choice: one of several. An owner is copied then, so the place itself is not shown.
 // List: and every node after it. Fields: the same for the values of a literal's fields or a match's arms.
 // Row: for a slice parameter. What comes back may then be a new slice that may be written.
 // Free: given to a generic call that may return it as it is. Temp: and that result is only lent, so an owner ends here.
 // Part: stored or given away, so only what it shows counts. Change: a mut argument. Inner: of a call in the argument
 struct{int z,how,via;}todo[24];int n=0,lists=0,x=node(j).pos;bool full=false;
 int via=0; // the call whose result the entry must be able to show in
 auto push=[&](int z,int how){if(!z)return;if(n<24)todo[n++]={z,how,via};else full=true;};
 const int part=j; // with its path, which only ownPart() asks for
 while(step(node(j).op)||node(j).op==Propagate)j=node(j).a;
 j=tail(j);
 const int call=j;
 // How argument z, number q of call at, is followed. Each once, or nested calls would multiply the work.
 auto argued=[&](int at,int z,int q,int inner){
 Decl&f=d[callee(node(at))];const bool pass=passes(at),sight=pass&&viewArgument(at);
 const bool named=f.views>>ViewHeld; // `view T` too, which has no ViewHeld of its own as T is no record
 const int ty=node(z).ty;if(ty<Named&&ty!=Str&&!param(ty)&&!sight&&!view(strip(z)))return -1; // a number shows nothing
 const bool given=f.tag==Enum||f.moves>>q&1,same=pass&&generic(f.types[q])&&(given||sight||!numbered(ty));const int row=f.tag!=Enum&&types.isSlice(f.types[q])?Row:0;
 if(same&&sight&&param(f.types[q]))return (inner&~Temp)|Free|row;
 // `cloned<T: Clone>(o: Option<view T>) -> Option<T>`: a T of its own comes back, which shows only what a T can hold.
 // Not when that T may be a `view str`, whose clone is one more view.
 if(same&&!sight&&!named&&q<60&&f.views>>q&1&&!holds(*this,node(at).ty,true)&&behindViews(f.types[q],f.fields[q]+2,params(f.ret))&&!viewRow(z))return -1;
 if(given)return inner|Part|(same?Free:0)|row;
 // `to_vec<T: Clone>(xs: [T]) -> Vec<T>`: the same for a list of values of its own.
 if(same&&!sight&&!named&&types.isSlice(f.types[q])&&!holds(*this,node(at).ty,true)&&!viewRow(z))return -1;
 // A result that names no view holds only values that the body was given, so never the place of an argument. What the
 // argument itself shows may come back. Not with std.mem.replace(mut x, y) or v.pop(): Blood has no such x or v.
 // And a K never comes back as a V: `m.remove(key) -> Option<V>`.
 if(same&&!named&&!(params(f.types[q])&params(f.ret)))return -1;
 if(same&&!named&&f.muts>>q&1&&param(f.types[q])&&!holds(*this,node(at).ty,true)&&ownSlot(z))return -1;
 if(same&&!named&&!(f.muts>>q&1&&holds(*this,node(at).ty,true)))return (inner&~Temp)|Part|Free|Out|(param(f.types[q])?0:Inside)|row;
 // A list of numbers then gives back numbers, also when the new list is given on as a slice: `pack(d[..].to_vec())`.
 if(!same&&pass&&!sight&&!named&&generic(f.types[q])&&!param(f.types[q]))return -1;
 // Nor does an argument without a T come back in the T of a result that holds no view: `new<T>(c: Config) -> Box<T>`.
 if(!same&&pass&&!sight&&!named&&!generic(f.types[q])&&!holds(*this,f.ret,true)&&!holds(*this,node(at).ty,true))return -1;
 if(!same&&onlyRead(at,z))return -1;
 return (inner&~Temp)|(f.muts>>q&1?(!types.isSlice(f.types[q])||sliceName(z))&&readBack(at)?Kept:Change:0)|(same?param(f.types[q])?Also:Also|Inside:0)|row;};
 auto arguments=[&](int at,int inner){
 const Node&v=node(at);
 push(v.a,inner|Args);
 if(int z=receiver(v))if(int how=argued(at,z,0,inner);how>=0)push(z,how);};
 const bool known=node(call).op==Call&&(lends(call)||passes(call));via=call;
 // The local is older than this, so it may outlive a name that the call was given.
 const int by=node(creator).op;const bool late=by==Assign||by==Set||by==Call;
 // A value without a place of its own ends with the function. A parameter may get another before that.
 auto gone=[&](int at){if(keeper<0||by==Call){fail(14,x);return;}while(at&&root(at)>=0)at=abs(role[at]);add(keeper,at?at:call,creator,HardView|Escapes);};
 // A list that the call made and that is given as a slice ends with the function, and so does what it was made of.
 if(known)arguments(call,listed(call)?Temp:0);else push(call,keeper>=0&&sighted?0:Part);
 while(n&&!r->error){
 int z=todo[--n].z,how=todo[n].how;via=todo[n].via;
 if(how&(List|Fields)){push(node(z).next,how);
 if(how&Fields){
 const int value=node(z).a,at=abs(role[value]);
 if(keeper>=0&&!(how&Free)&&node(at).op==Build)if(Decl*s=structOf(node(at).ty);s&&spelledView(*s,memberOf(*this,*s,node(z).pos)))how&=~Part;
 z=value;}
 how&=~(List|Fields);}
 if(how&Args){push(node(z).next,how);const int at=abs(role[z]);if(node(at).op!=Call){fail(8,x);return;}how=argued(at,z,position(at,z),how&~Args);if(how<0)continue;}
 z=tail(strip(z));if(int at=branched(z))z=at;
 const Node&v=node(z);
 if(v.op==If){push(v.b,how|Choice);push(v.c,how|Choice);continue;}
 if(v.op==Match){push(v.b,how|Choice|Fields);continue;}
 if(v.op==Default){push(v.a,how|Choice);push(v.b,how|Choice);continue;}
 if(v.op==Propagate||v.op==Typed){push(v.a,how);continue;}
 if(!known&&!(how&Free))how&=~Inside; // what takes the result is no call, so nothing says that the list itself stays behind
 if(known&&!(how&Free)&&!pointsInto(via,v.ty)){if(!(how&Also))continue;how=(how&~(Also|Change|Kept))|Part|Free;}
 else if(!(how&Free))how&=~Inside;
 if(v.op==Var||step(v.op)){
 if(root(z)<0){if(step(v.op))push(v.a,how);continue;}
 // What is in a list that z shows is what is in that list, which itself stays behind.
 if(const int of=how&Inside&&h->scope[root(z)]?rowOf(v.ty):0){
 bool behind=false;for(int q=h->scope[root(z)]-1;q>=0;q=items[q].next)behind|=items[q].flags&HardView&&rowOf(node(lender(items[q])).ty)==of;
 if(behind){
 if(++lists>32)full=true;
 else for(int q=h->scope[root(z)]-1;q>=0;q=items[q].next)
 push(lender(items[q]),!(items[q].flags&HardView)||rowOf(node(lender(items[q])).ty)==of?how:(how&~(Inside|Part|Also|Change|Kept))|Free);
 continue;}}
 bool slice=types.isSlice(v.ty),sight=view(z);
 bool flat=!slice&&!sight&&!(how&Part)&&plain(v.ty)&&rows(v.ty);
 bool direct=sight||flat||(slice?readOnly(root(z)):!(how&Part)&&!plain(v.ty));
 if(how&Inside)direct=false;
 const bool slot=behindView(z);if(slot)direct=false; // the record lends nothing of its own there
 const int past=direct&&!sight&&how&(Change|Kept)&&id>=0?behindOnly(via,v.ty):0;
 if(how&Choice&&direct&&!sight&&!slice&&!place(z).index){
 // It is a value of its own, which ends with the function.
 // Unless it is a view: a second name for an owner is none.
 bool shows=annotated(root(z));for(int q=h->scope[root(z)]-1;q>=0&&!shows;q=items[q].next)shows=items[q].flags&HardView;
 if(id<0&&!shows){if(fits(v.ty))gone(z);continue;}
 direct=false;}
 if(id<0&&how&Temp&&!slot&&dying(root(z))){if(fits(v.ty))gone(z);continue;}
 if(!direct&&!h->scope[root(z)]){
 // What a field written as a view gives out lies with the caller. Without a loan the local would pass for an owner that
 // ends here. To write that field ends the view, as in Blood, and to write another one does not. A value of its own, as
 // `b.names.get(key)` gives back, has no part of it.
 if(slot&&!(how&Out)&&id>=self->count&&(kept(root(z))||root(z)<self->count)&&fits(v.ty))add(id,z,creator,HardView);
 continue;}
 if(how&Part&&!direct&&v.op==Member&&!plain(v.ty)&&mute(z))continue; // given away, and what its neighbours show stays behind
 // The copy of a number or a Copy record, as `t.root` is, has no part of its owner, but may be made from a view in it.
 const bool copied=!direct&&!sight&&!slot&&!slice&&copies(v.ty)&&!holds(*this,v.ty,true);
 if(id>=0){lend(id,z,creator,HardView|flags|(how&Change?Lent:0)|(how&Row||slice||flat?Guess:0)|(direct&&(late||!types.isSlice(h->locals[id].ty))?Through:0)|(past?Past|past<<(SourceAt+1):0),direct,(how&Out&&!direct)||copied);continue;} // a record that shows a name is no name for its lender
 bool local=direct&&(fades(root(z))||ownPart(z==call?part:z)||(flat&&!h->scope[root(z)]&&!kept(root(z))&&!annotated(root(z))&&!types.isSlice(h->locals[root(z)].ty)));
 if(keeper>=0){
 const int from=root(z);
 if(local&&fits(v.ty)){if(by==Call)fail(14,x);else add(keeper,z,creator,HardView|Escapes);}
 else if(direct&&by!=Call&&from!=keeper&&from<self->count&&self->muts>>from&1&&fits(v.ty))add(keeper,z,creator,HardView|Escapes|Lasting);
 for(int q=h->scope[root(z)]-1;q>=0&&!r->error;q=items[q].next)if(items[q].flags&HardView&&lapses(items[q])&&fits(node(lender(items[q])).ty)){
 if(q>=1<<(31-SourceAt)){fail(8,x);return;}
 items[q].flags|=Origin;add(keeper,z,creator,HardView|Escapes|(q+1)<<SourceAt);}
 continue;}
 for(int q=h->scope[root(z)]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&lapses(items[q]);
 if(c?lost(z,c,direct):local&&lost(z,0,direct))fail(14,x);
 continue;}
 if(v.op==Call){
 if(int f=callee(v);f<0)continue;
 else if(d[f].tag==Enum||lends(z)||d[f].views>>ViewNamed){const bool made=d[f].tag==Enum;if(how&(Free|Also)&&!made)via=z;
 // A slice of records that is then copied: the records, not the place they lie in. So too for a list behind a view, of
 // which only values come back: `cache.view().get_cloned(key)`.
 const bool copied=how&Inside&&!made&&(types.isSlice(v.ty)||how&Out)&&!listed(z);
 arguments(z,Inner|(copied?Inside|Free|(how&Out):0)|(made&&how&(Free|Also)?Free:0));}
 else if(passes(z)){via=z;arguments(z,Inner|(how&Temp)|(how&Part?0:Temp));}
 // What a call made for this one ends with the function.
 else if(id<0&&(!(how&Part)||how&Temp)&&(!plain(v.ty)||listed(z)||rows(v.ty))&&fits(v.ty))gone(z);
 continue;}
 if(v.op==Build||(v.op==Variant&&v.b==2)){const int free=how&(Free|Also)?Free:0;push(v.a,Part|free|Fields);if(v.op==Build)push(v.b,Part|free);}
 else if(v.op==Variant||v.op==Tuple||v.op==Vector)push(v.a,Part|(how&(Free|Also)?Free:0)|List);
 else if((v.op==Cat||v.op==Show)&&id<0&&!(how&Part)&&fits(Str))gone(z);}
 if(full)fail(8,x);}
 // Where the result of call j, or the part j of one, goes.
 D __noinline__ void resultTo(int j,int m){
 int to=aux(j);
 if(m==Strict||m==Keep){
 Fate o=fate(j);if(!o.at)return;
 if(given(o.at))shown(j,-1,j,0,aux(o.at));
 else if(mode(o.at)==Yield)shown(j,-1,j);
 else if(o.holder>=0)shown(j,o.holder,o.creator,(o.joint?Joint:0)|(node(o.creator).op==Call?Stored:0));
 return;}
 if(given(j)){shown(j,-1,j,0,to);return;}
 if(m==Yield||((m==Blend||m==Taken)&&!to)){shown(j,-1,j);return;}
 if((m==Soft||m==BindUse||m==Blend||m==Taken)&&to&&(node(to).op==Let||node(to).op==Assign)&&node(to).c>0)
 shown(j,node(to).c-1,to,node(to).a==j?0:Joint);}
 // A call may store what it was given in any of its `mut` arguments. fate() says so for the first one and what is
 // moved. This is for the others, and for what one `mut` argument may hand to another.
 D __noinline__ void filled(int j){
 const Node&v=node(j);Decl&f=d[callee(v)];int k=0;
 // Most often a number goes into a list. What is written there shows nothing, whatever the list could show.
 {int q=0;bool any=false;U muts=f.muts;
 for(int z=argument(j,0);z&&!any;z=argument(j,z),q++)any=muts>>q&1?(muts&~(1ull<<q))!=0:f.moves>>q&1&&!inert(node(z).op);
 if(!any)return;}
 for(int to=argument(j,0);to&&!r->error;to=argument(j,to),k++){
 if(!(f.muts>>k&1))continue;
 int at=strip(to),id=(node(at).op==Var||step(node(at).op))?root(at):-1;
 const bool declared=id>=0&&(annotated(id)||declaresView(h->locals[id].ty));
 if(id<0||(!declared&&!holds(*this,h->locals[id].ty,true)))continue;
 int q=0;const bool keeps=keeper(id);
 for(int z=argument(j,0);z&&!r->error;z=argument(j,z),q++){
 if(q==k)continue;
 const bool changed=f.muts>>q&1;if((!changed&&(!(f.moves>>q&1)||!carries(z)))||(!declared&&!stores(j,to,z)))continue;
 int from=strip(z);
 if(!keeps)leaks(z,id,j);
 else if(changed){if((node(from).op==Var||step(node(from).op))&&root(from)>=0&&h->scope[root(from)])lend(id,from,j,HardView|Stored,false);}
 else if(k)shown(z,id,j,Stored);}}}
 // Whether the type alone says that a value shows something: a field written as a view, or a list of slices. Of a
 // record with a plain [T] field Blood reads what the function called does with it, see stores().
 D bool declaresView(int ty){return holds(*this,ty,Declared);}
 // Whether a local, or a parameter that belongs to this function, can be followed as the holder of what it is given.
 // Any other parameter lives on when the function ends.
 D bool keeper(int id){return id>=self->count||!(self->muts>>id&1);}
 // Whether value z may show something. A number or a copied record that is read from a holder does not.
 D __noinline__ bool carries(int z){
 z=tail(strip(z));const Node&v=node(z);
 if(v.op!=Var&&!step(v.op))return true;
 return types.isSlice(v.ty)||view(z)||(v.ty>=Named&&(!copies(v.ty)||holds(*this,v.ty,true)||(root(z)>=0&&annotated(root(z)))));}
 // Value z goes into parameter id, which the caller keeps, at node j. What a call gets has to be allowed there
 // and then. What an assignment puts there may be written over: the walk finds out at each way out, see exits().
 D void leaks(int z,int id,int j){target=id;sighted=node(j).op==Set&&viewSlot(node(j).a);shown(z,-1,j);target=-1;}
 // The same for the value of `h.x = z` and `h = z`.
 D __noinline__ void stays(int j,int id,int z){
 if(id<0||keeper(id)||(inert(node(z).op)&&number(node(z).ty))||(!annotated(id)&&!holds(*this,h->locals[id].ty,true))||!carries(z))return;
 // What a call makes anew shows nothing. In a field for a view it would end here, which shown() refuses.
 if(const Node&v=node(z);v.op==Call&&!(node(j).op==Set&&viewSlot(node(j).a)))
 if(const int c=callee(v);(c<0||(d[c].tag!=Enum&&!(d[c].views>>ViewNamed)))&&!lends(z)&&!passes(z))return;
 leaks(z,id,j);}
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
 // record field. Accept plain values, buffers of plain values and
 // slices without a task in them only.
 for(int k=0;k<d[c].count;k++)if(k!=q){
 int ty=d[c].types[k];
 // A slice counts as plain whatever is in it.
 if(types.isSlice(ty)){if(raceEscape(types.elem(ty),true))return false;continue;}
 int elem=vecElement(*this,ty);
 if(elem)ty=elem;
 // So does a record of numbers with such a slice beside them.
 if(!plain(ty)||linear(ty)||(holds(*this,ty,true)&&raceEscape(ty,true)))return false;}}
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
 int id=root(lender(items[q]));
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
 // owed: only whether it can hold a linear value, such as a task. Views are followed then.
 D __noinline__ bool raceEscape(int ty,bool owed=false){
 if(ty<Named)return param(ty);
 int seen[24],n=0;bool full=false;
 auto addType=[&](int t){
 if(t<Named)return;
 for(int i=0;i<n;i++)if(seen[i]==t)return;
 if(n==24)full=true;else seen[n++]=t;};
 addType(ty);
 for(int i=0;i<n&&!full;i++){
 int q=seen[i],kind=types.kind(q);
 if(kind==SliceOf&&!owed)return true;
 if(kind==FnOf||kind==BareFnOf||kind==Failing)continue;
 if(kind){
 addType(types.a(q));
 if(kind!=ArrayOf&&kind!=SimdOf&&kind!=SliceOf)addType(types.b(q));
 }else if(q<Named+r->nf){
 Decl&s=d[q-Named];
 if((s.flags&Linear)||(!owed&&s.space==StdTasksSpace&&eq(s.name,"CancelToken")))return true;
 if((s.tag==Struct||s.tag==Enum)&&s.views&&!owed)return true;
 int count=s.tag==Struct?s.count:s.tag==Enum?s.arity:s.tag==Refined?1:0;
 for(int k=0;k<count;k++)addType(s.tag==Enum?s.params[k]:s.types[k]);}}
 return full;}
 // Whether s is a linear type that a worker may read all the same, as Blood has it: no other one of std is.
 D bool lendable(const Decl&s){
 return s.space==StdSyncSpace?eq(s.name,"Mutex")||eq(s.name,"Channel")||eq(s.name,"Shared")||eq(s.name,"Sink")||eq(s.name,"Receiver"):
  s.space==StdOsSpace&&(eq(s.name,"Fd")||eq(s.name,"DirFd"));}
 // What a value must not hold: anything that a worker may not read, a Cell, or a view.
 enum Unfit{Unshared,Pinned,Shown};
 // Whether a value of type ty holds one in any of its parts. A Cell changes while it is only read. That a
 // type is Copy or plain says nothing: a slice is, whatever it shows. A type too large to look through is refused at token x: accepted unseen, a
 // Cell could reach another worker.
 D __noinline__ bool unfit(int ty,Unfit what,int x){
 int seen[256],n=0;bool full=false;
 // Calls: it lies in a Mutex or the like, which a worker may read, so only a function value in it counts.
 constexpr int Calls=1<<30;
 auto part=[&](int t,bool held=false){
 t=base(t);if(t<Named)return;
 if(held)t|=Calls;
 for(int i=0;i<n;i++)if(seen[i]==t)return;
 if(n==256)full=true;else seen[n++]=t;};
 part(ty);
 for(int i=0;i<n;i++){
 const bool held=seen[i]&Calls;int q=seen[i]&~Calls,kind=types.kind(q);
 // A worker may call a function value that it was given as such, but not take one out of another value.
 if(kind==FnOf||kind==BareFnOf){if(what==Pinned||(what==Unshared&&i))return true;continue;}
 if(kind==TupleOf){for(int z=types.a(q);z;z=types.b(z))part(types.a(z),held);continue;}
 if(kind==SliceOf&&what==Shown)return true;
 if(kind==OptionOf||kind==ArrayOf||kind==BufOf||kind==SliceOf||kind==ResultOf){part(types.a(q),held);if(kind==ResultOf)part(types.b(q),held);continue;}
 if(kind&&kind!=Instance)continue;
 int decl=(kind==Instance?types.a(q):q)-Named;if(decl<0||decl>=Open-Named)continue;
 Decl&s=d[decl];
 if(s.tag!=Struct&&s.tag!=Enum)continue;
 if(what==Shown){if(s.views)return true;}
 else if(!held){
 if(s.flags&Linear){if(lendable(s)){const bool whole=s.space==StdSyncSpace&&eq(s.name,"Shared");for(int z=types.b(q);kind==Instance&&z;z=types.b(z))part(types.a(z),!whole);continue;} // Blood looks for a Cell in this one only
 if(what==Unshared)return true;}
 if(s.space==StdCellSpace&&eq(s.name,"Cell"))return true;}
 if(kind==Instance){unsigned in=storedBy(decl);for(int z=types.b(q);z;z=types.b(z),in=in>>1&0x7fff7fff)if(in&0x10001)part(types.a(z),held);}
 int count=s.tag==Struct?s.count:s.arity;Members&parts=s.tag==Struct?s.types:s.params;
 for(int k=0;k<count;k++)part(parts[k],held);}
 if(full)fail(8,x);
 return false;}
 // What the block from node `from` to `to` takes from outside token x, where it begins, must be fit for a worker.
 D __noinline__ void captures(int from,int to,int x,Unfit what){
 // The locals with a function value, which only Pinned asks for, and the types found fit. Each is looked at once.
 int calls[32],fns=0,fit[16],fits=0;
 if(what==Pinned)for(int i=0;i<h->nl;i++)if(int kind=types.kind(base(h->locals[i].ty));kind==FnOf||kind==BareFnOf){
 if(fns==32){fail(8,x);return;}
 calls[fns++]=i;}
 for(int z=from;z<=to&&!r->error;z++){
 Node&a=node(z);
 auto outer=[&](int id){return id>=0&&h->locals[id].name<x;};
 // It only reads them, as in forkLoans().
 int to=a.op==Mut||a.op==Set||a.op==Move?a.a:isPlace(z)&&mode(z)==Lend?z:0;
 if((to&&outer(root(to)))||(a.op==Assign&&outer(a.c-1))){fail(21,a.pos);return;}
 // A call names a function value in the call itself. The last local of that name before it is meant.
 if(what==Pinned&&a.op==Call&&!a.b&&callee(a)<0)
 for(int i=fns-1;i>=0;i--)if(int id=calls[i];h->locals[id].name<a.pos&&same(a.pos,h->locals[id].name)){if(outer(id))fail(21,a.pos);break;}
 if(a.op!=Var||!outer(a.b-1))continue;
 const int ty=h->locals[a.b-1].ty;int k=0;while(k<fits&&fit[k]!=ty)k++;
 if(k<fits)continue;
 if(unfit(ty,what,a.pos)){fail(21,a.pos);return;}
 if(fits<16)fit[fits++]=ty;}}
 // The worker can borrow a place until its task is consumed. Keep these
 // loans on the same holder that flow() checks for a linear obligation.
 D __noinline__ void forkLoans(int j){
 Node&v=node(j);int creator=aux(j),push=scopePush(j),id=-1;
 bool race=v.c<0;
 if(!v.c){fail(13,v.pos);return;}
 int token=abs(v.c)-1,endBlock=-h->locals[token].ref;
 if(race){
 if(!creator||node(creator).op!=TaskGroup||raceEscape(v.ty)){fail(21,v.pos);return;}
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
 if(!race&&types.kind(v.ty)==Instance&&unfit(typeArgument(v.ty,0),Shown,v.pos)){fail(21,v.pos);return;}
 if(r->error)return;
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
 if(unfit(l.ty,Unshared,a.pos)||(a.b>self->count&&holds(*this,ty,false))){fail(21,a.pos);return;}
 if(r->error)return;
 // A number is copied when the worker starts, so it may change before the task is joined.
 if(ty<Named&&ty!=Str&&!param(ty))continue;
 if(race)continue; // No handle survives the expression.
 if(push){
 int from=a.b-1;
 if(!retained(from,token,j)){fail(13,a.pos);return;}
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)
 if(!retained(root(lender(items[q])),token,j)){fail(13,a.pos);return;}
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
 // A string bound by a pattern can keep borrowing the match subject through
 // a local result, even beside an owned arm. If the subject's last use is
 // the match itself, leave the usual transfer to the result alone.
 D __noinline__ bool matchString(int j){
 int to=aux(j);
 if(!until||!to||node(to).op!=Let||!node(to).c)return false;
 int branch=node(to).a;
 if(node(branch).op!=Match)return false;
 int subject=node(branch).a;
 if(node(subject).op!=Var||mode(subject)!=Peek)return false;
 int id=root(subject);
 if(id<0||until[id]<=subject||h->scope[id]||kept(id))return false;
 for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next){
 Item&i=items[q];
 if(i.place!=subject||i.creator<=subject||mode(i.creator)!=PatUse)continue;
 add(node(to).c-1,subject,to,HardView|Joint);
 put(j,ReadUse);
 return true;}
 return false;}
 // Whether j reads a plain field of a value made right there, whose linear part is then lost. Blood allows
 // this only where the field is at once the value of a local.
 D __noinline__ bool dropsRest(int j){
 Node&v=node(j);int a=v.a,op=node(a).op;
 if(mode(j)==FieldUse)return false; // it names a field of a literal
 if((op!=Call&&op!=Build&&op!=Tuple)||!linear(node(a).ty)||linear(v.ty))return false;
 if(int c=callee(node(a));op==Call&&(c<0||d[c].views>>ViewResult))return false;
 if(j<h->nn){Node&up=node(j+1);if((up.op==Let||up.op==Assign||up.op==Set)&&(up.a==j||up.b==j))return false;}
 return true;}
 // Whether collect() has nothing to do for node v, which is no name of a local. The long way through all its tests
 // costs time even where none applies, so the most common nodes are known here. Anything else may say false.
 D bool quiet(const Node&v,int m){
 if(v.op==Block||v.op==If)return true;
 if(v.op==Tuple||v.op==Variant||v.op==Vector)return m!=Unused;
 if(v.op==Assign)return v.c<=0||(keeper(v.c-1)&&!h->scope[v.c-1]);
 const int c=callee(v);if(c<0||m!=ReadUse||d[c].muts|d[c].moves||(c<Job::base&&d[c].space==StdTasksSpace))return false;
 // elements() looks at an argument that is a part of something, or a choice.
 auto part=[&](int z){const int op=node(z).op;return step(op)||op==Block||op==If||op==Match;};
 if(v.b>0&&part(v.b))return false;
 for(int z=v.a;z;z=node(z).next)if(part(z))return false;
 return true;}
 // Whether the value that j assigns is made of local id. It may show then what id showed.
 D bool ofItself(int j,int id){
 for(int z=first(j);z<j;z++)if(node(z).op==Var&&root(z)==id)return true;
 return false;}
 // Whether statement j writes over all that local id showed, see replaces().
 D bool rewrites(int j,int id){
 const Node&v=node(j);
 return v.op==Assign?v.c-1==id&&!ofItself(j,id):v.op==Set&&mode(v.a)==SubUse&&aux(v.a)&&root(v.a)==id;}
 // Whether branch z does that in a statement of its own, or never ends.
 D __noinline__ bool covered(int z,int id){
 if(node(z).ty==Bottom)return true;
 if(node(z).op!=Block)return false;
 int steps=0;for(z=node(z).a;z&&++steps<=1024;z=node(z).next)if(rewrites(z,id))return true;
 return false;}
 // Whether branch z, which comes later, never ends and doesn't name the local either.
 D __noinline__ bool aside(int z,int id){
 if(!z||node(z).ty!=Bottom||z-first(z)>1024)return false;
 for(int q=first(z);q<=z;q++)if(node(q).op==Var&&root(q)==id)return false;
 return true;}
 // Statement j writes over all that local id showed. Where it stands in the block that declares id, or in a branch
 // there when every one before does it too and none after it goes on, every later use comes after it. So what follows, a return above all, need not ask
 // about the views from before. The walk still has them.
 D __noinline__ void renewed(int j,int id){
 int begin=first(j);
 if(node(j).op==Assign&&ofItself(j,id))return;
 auto over=[&](const Item&i){return i.creator>0&&i.creator<begin&&(i.flags&(HardView|Lent))==HardView;};
 int q=h->scope[id]-1;while(q>=0&&!over(items[q]))q=items[q].next;
 if(q<0)return;
 for(int s=j,steps=0;;){
 if(++steps>1024)return;
 int z=first(s)-1;
 for(int k=0;k<3&&z>0&&node(z).op==Var&&!node(z).next;k++)z--; // the name before an `=` or a literal, which is in no tree
 if(z>0&&node(z).next==s){if(node(z).op==Let&&node(z).c-1==id)break;s=z;continue;}
 // s is the first of its block, or a branch.
 int t=s;while(node(t).next&&++steps<=1024)t=node(t).next;
 if(steps>1024||t>=h->nn)return;
 const int up=t+1;const Node&v=node(up);
 if(v.op==Block&&v.a==s){s=up;continue;}
 if(v.op==If&&v.c==s){if(!covered(v.b,id))return;s=up;}
 else if(v.op==Arm&&v.a==s){
 int end=up;for(int y=v.next;y;end=y,y=node(y).next)if(!aside(node(y).a,id)||++steps>1024)return;
 if(end>=h->nn||node(end+1).op!=Match)return;
 s=end+1;for(int y=node(s).b;y&&y!=up;y=node(y).next)if(!covered(node(y).a,id))return;
 }else{
 int q=up;while(q<h->nn&&q<up+1024&&!(node(q).op==If&&node(q).b==s))q++;
 if(node(q).op!=If||node(q).b!=s||!aside(node(q).c,id))return;
 s=q;}
 begin=min(begin,first(s));} // what the other branches put there stays
 int last=-1;
 for(q=h->scope[id]-1;q>=0;){
 const int next=items[q].next;
 if(!over(items[q]))last=q;else if(last<0)h->scope[id]=next+1;else items[last].next=next;
 q=next;}}
 D void collect(){
 if(lists)for(int j=0;j<h->nl;j++)h->scope[j]=0;
 for(int j=0;j<self->count;j++)if(self->moves>>j&1&&self->types[j]>=Named&&(linear(self->types[j])||taskList(self->types[j])))owe(-1-j,0,self->types[j]);
 for(int j=1;j<=h->nn&&!r->error;j++){
 const Node&at=node(j);const int op=at.op,m=mode(j);if(inert(op))continue;
 // A local that is only read, and the copy of a number: nothing below applies. Most nodes that get here are one.
 if(op==Var?!scoped&&!(at.c&Viewed)&&(m<=FieldUse||(m==Strict&&(number(at.ty)||at.ty==Bool))):quiet(at,m))continue;
 Node v=at;
 if(m==Unused&&fresh(j)&&linear(v.ty))fail(17,v.pos);
 if(v.op==Member&&dropsRest(j))fail(17,v.pos);
 if(v.op==Call?v.a&&(v.b>0||node(v.a).next):v.op==CallOf)elements(j); // only beside another argument
 if(v.op==Set&&step(node(v.a).op)){written(v.a,false);if(const int id=root(v.a);id>=0&&!keeper(id))stays(j,id,v.b);}
 if(v.op==Assign&&v.c>0){if(!keeper(v.c-1))stays(j,v.c-1,v.a);else renewed(j,v.c-1);}
 if(v.op==Set&&mode(v.a)==SubUse&&aux(v.a))renewed(j,root(v.a));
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
 if(view&&m==Blend&&v.op==Var&&v.ty==Str&&matchString(j))continue;
 // What a parameter lent stays its own: the new local is one more view of it.
 bool lent=false;if(view)for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)lent|=readOnly(root(lender(items[q])));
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
 if(layered(root(j)))fail(12,v.pos); // an operation only reads what its layer holds
 for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)
 // Changing a container of views does not change what they show.
 if(readOnly(root(lender(items[q])))&&!(items[q].flags&Guess)&&!(items[q].flags&HardView&&(types.kind(v.ty)==Instance||carrier(v.ty))))fail(12,v.pos);}}
 else if(v.op==TaskFork)forkLoans(j);
 else if(v.op==TaskTimeout)captures(first(v.b),v.b,v.pos,Unshared);
 else if(v.op==TaskGroup){
 for(int q=v.c;q;q=types.b(q))if(raceEscape(types.a(q))){fail(21,v.pos);return;}}
 else if(v.op==Let&&v.c){
 int id=v.c-1,from=v.a;
 // A drain helper may own a task list without opening a scope itself.
 if(!isPlace(from)&&(linear(h->locals[id].ty)||taskList(h->locals[id].ty))&&(callee(node(from))<0||!(d[callee(node(from))].views>>ViewResult)))owe(j,j,h->locals[id].ty);
 }
 else if(int c=callee(v);c>=0){
 // A returned view may show anything that was lent to the call.
 if(m!=ReadUse&&m!=Unused&&(lends(j)||passes(j)))resultTo(j,m);
 // par_map, run_workers and the like run their callback on workers.
 if(c<Job::base&&d[c].space==StdTasksSpace)for(int z=v.a;z;z=node(z).next)
 if(int q=unwrap(z);node(q).op==Closure)captures(first(node(q).b),node(q).b,node(q).pos,Pinned);
 if(d[c].muts&&(d[c].muts|d[c].moves)&((d[c].muts|d[c].moves)-1)&&(d[c].tag==Fn||d[c].tag==Sig))filled(j);
 if(d[c].muts|d[c].moves)aliases(j);}
 // Of a call without a declaration, only an argument `mut x` changes anything. Most are built in, like len.
 else if((step(v.op)||(v.op==Propagate&&(m==Strict||m==Keep)))&&m!=ReadUse&&m!=SubUse&&m!=FieldUse&&m!=Unused&&v.ty>=Named&&holds(*this,v.ty,true))resultTo(j,m); // a part of a result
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
 Item&i=items[q];int from=root(lender(i));if(i.flags&Guess)continue;
 if(readOnly(from)?slice||!(i.flags&HardView):slice&&i.flags&HardView&&(i.flags&(Lent|Ranged))!=Lent&&!(node(i.place).op==Var&&from<self->count&&self->muts>>from&1)){fail(12,node(j).pos);return;}}}
 // Whether nothing that belongs to the caller is reached through this local.
 D bool owned(int id){
 if(kept(id))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(kept(root(lender(items[q]))))return false;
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
 U yonder,sourced; // the items that are Beyond with a slice that can be written, and those that are Given
 U leaving,lasting; // the items that are Escapes, and those of them that are Lasting. See exits()
 // Which of the items that are held may not be at a way out.
 D U escaping(U held){return held&leaving&~(lasting&~now.stale);}
 U ended,truly;     // of brief, those whose local has ended. Views that something was read through, see beside()
 U brief;           // views that an assignment or a push gave to a local, of a local that may end before it
 U after;           // places the ensures clauses read
 U seen;            // the lender was used after the borrow
 D __noinline__ void start(int from){
 low=from;count=min(64,n-low);top=0;inner=-1;
 char*p=(char*)(h->ir+h->no);U left=(char*)(h->ir+h->ops-(proofs?ProofSlots:0))-p,head=(U(count)*sizeof(Entry)+7)&~7ull;
 if(left<head){small();return;}
 e=(Entry*)p;p+=head;left-=head;near=nullptr;
 if(count>8&&left>=128*sizeof(U)){near=(U*)p;p+=128*sizeof(U);left-=128*sizeof(U);for(int q=0;q<128;q++)near[q]=0;}
 frames=(Frame*)p;depth=left/sizeof(Frame);
 yonder=sourced=ended=truly=leaving=lasting=brief=handing=roots=holders=makers=exclusive=hard=joint=owed=lent=mutable_=needs=reads=after=seen=pending=0;lentAt=0;
 for(int q=0;q<count;q++){
 Item&i=item(q);e[q]={i.holder,i.creator,-1,0,0,0,0,false,false,where(i)};U bit=1ull<<q;
 if(i.holder>=0&&(i.flags&(Beyond|Escapes))==Beyond&&(paired||!opens(i))){e[q].place=Place{-1,0,{},false};if(opens(i))yonder|=bit;} // see reached()
 if((i.flags&(Given|Escapes))==Given)sourced|=bit;
 roots|=1ull<<(e[q].place.root&63);
 if(near){near[e[q].place.root&63]|=bit;if(i.holder>=0)near[i.holder&63]|=bit;near[64+(i.creator&63)]|=bit;}
 if(int op=node(max(i.creator,0)).op;op==Call||op==CallOf||op==Set)makers|=1ull<<(i.creator&63);
 if(int op=node(max(i.creator,0)).op;(op==Assign||op==Set||op==Call)&&i.holder>=0&&i.flags&HardView&&(i.flags&Escapes||(e[q].place.root>=self->count&&dying(e[q].place.root))))brief|=bit;
 if(i.flags&Escapes){leaving|=bit;if(i.flags&Lasting)lasting|=bit;}
 if(i.holder>=0)holders|=1ull<<(i.holder&63);
 if(i.holder!=Moved)lent|=bit;
 if(i.holder==Passed)handing|=bit;
 if(i.holder==Owed)owed|=bit;
 if(i.flags&Joint)joint|=bit;
 if(i.flags&HardView)hard|=bit;
 // A record of numbers that a call was lent may still be read beside what came back, as in Blood.
 if(i.flags&Lent&&!(i.flags&Guess&&structOf(node(i.place).ty)&&plain(node(i.place).ty)))exclusive|=bit;
 if(unsigned(e[q].place.root)<unsigned(self->count)&&self->muts>>e[q].place.root&1)mutable_|=bit;}
 now=Flow{};now.fresh=now.bound=0;
 for(int q=0;q<count;q++)if(owed>>q&1&&item(q).place<0)now.held|=1ull<<q;}
 // Only enter() makes a frame that something goes back to. An If sets its exit itself.
 D void push(bool exit=true){if(top==depth){small();return;}Frame&f=frames[top++];f.kind=BranchFrame;f.saved=now;f.spoils=f.moves=0;if(exit)f.exit=Flow{};}
 D __noinline__ void enter(int kind,int at){push();if(r->error)return;frames[top-1].back=Flow{};frames[top-1].kind=kind;frames[top-1].start=at;frames[top-1].needs=needs;frames[top-1].reads=reads;frames[top-1].outer=inner;frames[top-1].opened=0;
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
 walked=backs=0;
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
 o.named|=f.back.named&~o.bound; // bound: also a debt made or paid in this pass
 o.held|=f.back.held&~o.bound;o.used|=f.back.used&~o.bound;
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
 const U quiet=reads&~(truly|ended);reads&=~quiet; // only numbers beside them were read, and their locals live on
 // So is a view whose name is declared in this loop: each pass binds it anew before it is read.
 for(U w=f.back.stale&reads;w;w&=w-1){
 int id=e[__ffsll(w)-1].holder;
 if(id<0||h->locals[id].name<x){fail(13,x);break;}
 reads&=~(w&-w);}
 // The same where such a name was held while the value it shows was named again.
 for(U w=f.back.named&reads;w;w&=w-1)if(int id=e[__ffsll(w)-1].holder;id>=0&&h->locals[id].name>x)reads&=~(w&-w);
 if(f.back.named){suspects(f.back.named&reads,x);rereads(f.back.named&needs);}
 reads|=quiet;
 seen|=f.back.out&needs;now=f.exit;
 // Only this loop feeds the break path. A loop inside its else arm
 // must not add moves to a path on which that arm never ran.
 if(top&&frames[top-1].kind==ElseFrame){
 passed(frames[top-1].exit,f);frames[top-1].kind=BranchFrame;}
 passed(now,f);
 }else{U seen=now.used;now=f.saved;now.used|=seen;}
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;}
 // Which of the views that a parameter must not keep the deferred action at z writes over, whatever happens in it.
 D __noinline__ U mends(int z){
 U all=0;
 for(z=node(z).op==Block?node(z).a:z;z;z=node(z).next){
 const Node&v=node(z);const int id=v.op==Assign?v.c-1:v.op==Set?root(v.a):-1;if(id<0)continue;
 for(U w=leaving&about(id);w;w&=w-1){
 const int q=__ffsll(w)-1;if(e[q].holder!=id)continue;
 if(v.op==Set){Place o=place(v.a),to=keptAt(q);if(o.index||to.index||!covers(o,to))continue;}
 all|=w&-w;}}
 return all;}
 D void dies(){now=Flow{};}
 // Where to report that a deferred action uses what is gone: at that action, else at x.
 D __noinline__ int blame(int from,U bad,int x){
 for(int j=from;j<=h->nn;j++)if(node(j).op==Defer&&node(j).pos<x&&((U)(unsigned)node(j).ty<<32|(unsigned)node(j).c)&bad)return node(j).pos;
 return x;}
 D __noinline__ void exits(int x,bool failing){
 if(now.gone&mutable_&~joint)fail(16,x);
 if(now.named)rereads(now.named&(now.later|(failing?now.failing:after)));
 if(U bad=now.gone&~owed&(now.later|(failing?now.failing:after)))fail(11,blame(1,bad,x));
 if(now.held&owed&~(failing?now.failing:0))fail(17,x);
 if(U out=escaping(now.held&~(now.later|(failing?now.failing:0))))fail(out&lasting?13:14,node(item(__ffsll(out)-1).place).pos);}
 // Control leaves for the end of frame q or its next pass: what was deferred since that frame began runs now.
 D __noinline__ void unwind(int q,int x,bool failing){
 U later=now.later&~frames[q].saved.later,onError=now.failing&~frames[q].saved.failing;
 if(now.named)rereads(now.named&(later|(failing?onError:0)));
 if(U bad=now.gone&~owed&(later|(failing?onError:0)))fail(11,blame(frames[q].start,bad,x));
 needs|=(later|(failing?onError:0))&~now.fresh;
 if(failing)now.held&=~(onError&owed);
 now.held&=~((later|(failing?onError:0))&leaving);
 now.gone|=frames[q].moves&(later|(failing?onError:0));
 now.stale|=now.held&frames[q].spoils;pending=0;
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
 // The same for what a pattern declares between two nodes, on a way o.
 D void expire(Flow&o,int from,int to=INT_MAX){
 for(U w=o.held&brief;w;w&=w-1)if(unsigned at=e[__ffsll(w)-1].born;at>=unsigned(from)&&at<=unsigned(to)){o.stale|=w&-w;ended|=w&-w;}}
 // The locals declared at node `from` or later end here. A linear value may not, and nothing shows the others any more.
 D __noinline__ void ends(int from,int x){
 expire(now,from);
 if(!(now.held&owed))return;
 for(int q=0;q<count;q++)if(now.held&owed&1ull<<q&&e[q].creator>=from)fail(17,x);}
 D __noinline__ void declare(int id,int at){
 if(!((roots|holders)>>(id&63)&1))return;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(e[q].place.root==id){e[q].born=at;now.gone&=~bit;now.fresh|=bit;now.out&=~bit;if(owed&bit&&e[q].creator==at){now.held|=bit;now.bound|=bit;now.failing&=~bit;}}
 if(rounds&&e[q].holder==id&&e[q].creator!=at&&node(at).op==Let){now.held&=~bit;now.stale&=~bit;now.used&=~bit;now.named&=~bit;}
 if(e[q].holder==id&&bit&brief){now.stale&=~bit;now.held&=~bit;now.bound|=bit;} // assigned further on
 if(e[q].holder==id&&e[q].creator==at){
 // A linear value that a loop or a block hands to its let may not show what was declared in there and ends with it.
 // A slice only names a list, which is asked for itself.
 if(hard&bit&&node(at).op==Let&&e[q].born<unsigned(at)&&e[q].born>=unsigned(first(at))&&!types.isSlice(h->locals[e[q].place.root].ty)&&linear(h->locals[id].ty))fail(14,node(at).pos);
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
 if(!changed)outdated(root(j),v.pos,j);
 else if((changed>0||view(j))&&hit(j,changed)&&!(changed>0&&spares(giver,lending,place(changed),place(j))))fail(changed<0?13:15,v.pos);
 j=first(j);}}}
 // A closure takes a local as a whole. The length of an array never changes.
 D __noinline__ void captures(int j,int changed){
 for(int q=first(node(j).b);q<j;q++)if(node(q).op==Var){
 int id=root(q),up=node(q+1).op==Member&&node(q+1).a==q?base(node(q).ty):0;
 if(id<0||h->locals[id].name>=node(j).pos||(up&&(types.isArray(up)||types.isSlice(up))))continue;
 if(!changed)outdated(id,node(q).pos);
 else if(hit(q,changed))fail(15,node(q).pos);}}
 D void outdated(int id,int x,int j=0){
 if(id>=0)for(U w=now.stale&about(id);w;w&=w-1)if(e[__ffsll(w)-1].holder==id){
 // A nested read finishes before the outer call changes its argument.
 // Recheck pending here in case another argument changed it since access().
 if(j&&(pending&(w&-w))&&mode(j)==ReadUse&&early(j))continue;
 fail(13,x);return;}}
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
 // The literal of a tuple, a list, a record or a variant that place j is an element of, or 0.
 D __noinline__ int literalOf(int j){
 int up=partOf(j),op=up?node(up).op:0;if(op==Tuple||op==Vector||op==Build||op==Variant)return up;
 int c=op==Call?callee(node(up)):-1;return c>=0&&d[c].tag==Enum?up:0;}
 // An owner named as an element of such a literal is given away when the literal is made. Later
 // elements may still borrow it, go through it, or read a number in it. They may not name it again.
 D __noinline__ U readable(U bad,int j,int m){
 Node&v=node(j);int up=partOf(j),op=node(up).op,ty=node(j).ty;
 int of=v.op==Range?ty:v.op==Member&&node(v.a).op==Range?node(v.a).ty:0;
 bool range=of&&of!=Str,length=v.op==Member&&!(v.c&~Viewed)&&!range; // the length of a str reads all of it, and so does a range
 bool borrows=m==ReadUse&&up&&(op==ForIn||op==Show||(op==Call&&(node(up).a||!(eq(node(up).pos,"clone")||(ty==Str&&eq(node(up).pos,"len"))))));
 bool number=ty<Named&&ty!=Str&&!param(ty)&&(step(v.op));
 if(length||of==Str||!(borrows||number||range))return bad;
 for(U w=bad;w;w&=w-1){int in=e[__ffsll(w)-1].inside;if(j<in&&(range||in!=up))bad&=~(w&-w);}
 return bad;}
 // Whether use m of a place of type ty moves it. index: the place lies in a list.
 D __noinline__ bool gives(int ty,int m,bool index){
 if(m==Force)return true;
 if((m!=Strict&&m!=Keep&&m!=Soft&&m!=Yield)||copies(ty))return false;
 return m==Keep||(m==Strict?!(index&&plain(ty)):!(m==Yield&&self->views>>ViewResult)&&!plain(ty));}
 // A call changes what it was lent when it runs, so its later arguments may still read a view of that.
 // pending: the views that place lentAt outdated and nothing else has since.
 U pending;int lentAt;
 D bool isNumber(int ty){ty=base(ty);return ty<Named&&ty!=Str&&!param(ty);}
 // Whether nothing of the view read at j outlives the argument it stands in.
 D __noinline__ bool early(int j){
 if(j<=lentAt||(inner>=0&&frames[inner].start>lentAt))return false;
 int call=0;
 for(int q=j+1;q<=h->nn&&!call;q++)if(node(q).op==Call)for(int z=argument(q,0);z;z=argument(q,z))if(strip(z)==lentAt){call=q;break;}
 if(!call)return false;
 if(isNumber(node(j).ty))return true;
 // Up from the view to the first value that cannot show it any more.
 for(int z=j,n=0;n<32;n++){
 int up=abs(role[z]);
 for(int q=z+1;q<call&&q<=z+64&&!up;q++)if(step(node(q).op)&&node(q).a==z)up=q; // a field of a value knows it, not the other way round
 if(up<=0||up>=call)return false;
 Node&v=node(up);const int ty=v.ty;
 if(v.op==Call){
 int dest=callee(v);
 if(dest<0){
 if(v.c<0)return false; // of a function value
 if(isNumber(ty))return true;
 // Built-in clone has no callee declaration. Its result is independent for a string or a vector of numbers.
 if(v.b!=z||v.a||v.c||!eq(v.pos,"clone")||v.ty!=node(z).ty)return false;
 if(ty==Str)return true;
 int elem=vecElement(*this,ty);if(elem&&isNumber(elem))return true;
 return false;}
 if(d[dest].tag!=Enum){
 if(d[dest].muts)return false; // it may keep the view in there
 if(!types.isSlice(ty)&&!lends(up)&&!passes(up))return true;}}
 else if(step(v.op)){if(isNumber(ty))return true;}
 else if(v.op!=Build&&v.op!=Variant&&v.op!=Tuple&&v.op!=Vector&&v.op!=Typed&&v.op!=Move)return false;
 z=up;}
 return false;}
 // Where the holder keeps what item i lends: the place that was assigned, and when a struct literal was, the field in it.
 D __noinline__ Place storedAt(const Item&i){
 const Node&by=node(i.creator);Place o{i.holder,0,{},by.op!=Assign};
 if(by.op==Set)o=place(by.a);
 return o.index||!(i.flags&Escapes)?o:within(o,i.place,i.creator);}
 D Place within(Place o,int at,int end){
 int part[6],n=0;
 // `h = H { .. }` is not the parent of its value.
 for(int steps=0;at>0&&at!=end&&(node(end).op!=Assign||at!=node(end).a);steps++){
 const int up=abs(role[at]);if(!up||steps==64)return o; // too deep to tell: then all of it
 const Node&v=node(up);
 if(v.op==Call||v.op==Variant||v.op==Tuple||v.op==Vector||v.op==Closure)n=0; // what lies below is a part of something else
 else if(v.op==Build){
 // The field is mostly the node behind its value.
 int q=0,z=0;if(v.b!=at){z=at+1;if(z>h->nn||node(z).op!=Member||node(z).a!=at)for(z=v.a;z&&node(z).a!=at;)z=node(z).next;}
 if(int ty=types.kind(v.ty)==Instance?types.a(v.ty):v.ty;z&&ty>=Named&&ty<Open)q=memberOf(*this,d[ty-Named],node(z).pos)+1;
 if(q<=0)n=0;
 else{if(n==6)for(n=0;n<5;n++)part[n]=part[n+1];part[n++]=q;}}
 at=up;}
 while(n&&o.n<6)o.part[o.n++]=part[--n];
 return o;}
 // storedAt() of item q of this group. It goes up the tree, and each use of the holder asks for all its items, so the
 // answer is kept: bit 63 known, 62 index, then n in 3 bits and up to six parts of 9 bits. The root is the holder.
 D __noinline__ Place keptAt(int q){
 U&s=e[q].stored;
 if(!s){
 Place o=storedAt(item(q));bool fits=true;for(int k=0;k<o.n;k++)fits&=unsigned(o.part[k])<512;
 if(!fits)return o;
 U all=1ull<<63|U(o.index)<<62|U(o.n)<<54;for(int k=0;k<o.n;k++)all|=U(o.part[k])<<9*k;
 s=all;}
 Place o{e[q].holder,int(s>>54&7),{},bool(s>>62&1)};for(int k=0;k<o.n;k++)o.part[k]=s>>9*k&511;
 return o;}
 // Which of the views w that assignments to parts of a local gave it do not matter to a use of its part p:
 // those in other parts, and for a write also those it replaces.
 D __noinline__ U apart(U w,const Place&p,bool write){
 U all=0;
 for(;w;w&=w-1){
 const int q=__ffsll(w)-1,by=node(e[q].creator).op;if(by!=Set&&(by!=Assign||!(item(q).flags&Escapes)))continue;
 Place o=keptAt(q);U bit=w&-w;if(o.index||p.index)continue;
 if(!overlap(o,p))all|=bit;
 else if(write&&covers(p,o)){all|=bit;now.stale&=~bit;now.named&=~bit;now.held&=~bit;now.used&=~bit;now.bound|=bit;}}
 return all;}
 // The items that a use of local id can concern. One that was put into a parameter and is neither held nor ended nor
 // named here, as it was written over or comes later, only matters to a loop, a closure or a deferred action: no use of its
 // holder reads it, and a change of its lender spoils only what is held.
 D U live(int id){return loops?about(id):about(id)&(~leaving|now.held|now.stale|now.named);}
 // What lies behind the slice of a record that an item in yonder stands for.
 D Place behind(const Item&i){
 const int at=lender(i);Place p=place(at);slices(node(at).ty,0,i.flags>>SourceAt&3,&p);return p;}
 // Whether local id got something from local of other than a number or what a call made, whenever that was. -1: no. 0: as
 // a part of its value. Else the place in of that it got as its whole value. The last answers are kept.
 struct Got{int id,of,at;}got[4];int gots,sought; // sought: nodes seen for this so far
 struct Heirs{int of;U all;}known[3];int knows;
 D int gotten(int id,int of){
 int k=0;while(k<min(knows,3)&&known[k].of!=of)k++;
 if(k==min(knows,3)){k=knows++%3;known[k]={of,heirs(of)};}
 if(!(known[k].all>>(id&63)&1))return -1;
 for(int q=0;q<min(gots,4);q++)if(got[q].id==id&&got[q].of==of)return got[q].at;
 const int at=origin(id,of,0);got[gots++&3]={id,of,at};return at;}
 // Hashed, all locals of the tree h for which origin() may find something from local of. So most are never looked for one by one.
 D __noinline__ U heirs(int of){
 U all=0,before=~0ull;
 for(int pass=0;all!=before;pass++){
 if(pass==4)return ~0ull; // there may be more
 before=all;
 auto has=[&](int z){const int from=under(z);return from>=0&&(from==of||all>>(from&63)&1);};
 for(int q=1;q<=h->nn;q++){
 const Node&v=node(q);const int by=v.op&~Handed;
 if(by==LetPat||by==Is||by==Match){
 if(!has(by==LetPat?v.b:v.a))continue;
 auto binds=[&](int at){for(int z=first(at);z<=at;z++)if(const int op=node(z).op&~Handed;(op==PatBind||op==PatField)&&node(z).b>0)all|=1ull<<(node(z).b-1&63);};
 if(by==Match){for(int z=v.b;z;z=node(z).next)binds(node(z).b);}
 else binds(by==LetPat?v.a:v.b);
 continue;}
 if((by!=Let&&by!=Assign)||v.c<=0||!v.a||all>>(v.c-1&63)&1)continue;
 for(int z=v.a,low=first(z);z>=low;z--){
 const int op=node(z).op&~Handed;if(op==Call||op==CallOf||op==Closure){z=first(z);continue;}
 if(op!=Var&&!step(op))continue;
 const int ty=base(node(z).ty);const bool yes=!number(ty)&&ty!=Bool&&has(z);z=first(z);
 if(yes){all|=1ull<<(v.c-1&63);break;}}}}
 return all;}
 D __noinline__ int origin(int id,int of,int level){
 int found=-1;if((sought+=h->nn)>1<<20)return 0;
 for(int q=1;q<=h->nn;q++){
 const Node&v=node(q);const int by=v.op&~Handed;int all=0;
 if((by==Let||by==Assign)&&v.c-1==id)all=v.a;
 else if(by==LetPat||by==Is||by==Match){ // it may be a name in the pattern
 const int subject=by==LetPat?v.b:v.a,from=under(subject);if(from<0||from==id)continue;
 auto binds=[&](int at){for(int z=first(at);z<=at;z++)if(const int op=node(z).op&~Handed;(op==PatBind||op==PatField)&&node(z).b-1==id)return true;return false;};
 bool bound=false;
 if(by==Match){for(int z=v.b;z&&!bound;z=node(z).next)bound=binds(node(z).b);}
 else bound=binds(by==LetPat?v.a:v.b);
 // What is taken apart may be another local that got something from it.
 if(bound&&(from==of||level==3||origin(from,of,level+1)>=0))found=0;
 continue;}
 if(!all)continue;
 while((node(all).op&~Handed)==Mut||(node(all).op&~Handed)==Move)all=node(all).a;
 for(int z=all,low=first(all);z>=low;z--){
 const Node&u=node(z);const int op=u.op&~Handed,top=z;if(op==Call||op==CallOf||op==Closure){z=first(z);continue;}
 if(op!=Var&&!step(op))continue;
 const int from=under(z),ty=base(u.ty);z=first(z);
 if(from<0||from==id||number(ty)||ty==Bool)continue;
 if(from==of){if(top==all)return all;found=0;}
 else if(level==3||origin(from,of,level+1)>=0)found=0;}} // that deep it is not known
 return found;}
 // Whether what lies at t in record of was for sure given another slice than one of id, before node at runs: by a statement
 // before it in a block around it, with nothing from either of the two in its value, and id not named in between.
 D __noinline__ bool replaced(int of,int id,int at,const Place&t){
 bool yes=false;if((sought+=at)>1<<20)return false;
 for(int z=1;z<at;z++){
 const Node&v=node(z);const int op=v.op&~Handed;
 if(op==Var&&v.b-1==id)yes=false;
 if(op==Assign?v.c-1!=of:op!=Set||root(v.a)!=of||!covers(place(v.a),t))continue;
 const int value=op==Set?v.b:v.a;yes=true;
 for(int q=first(value);q<=value&&yes;q++)if((node(q).op&~Handed)==Var)
 if(const int from=node(q).b-1;from==id||from==of||gotten(from,id)>=0||gotten(from,of)>=0)yes=false;
 if(!yes)continue;
 yes=false;for(int s=v.next;s&&!yes;s=node(s).next)yes=first(s)<=at&&at<=s;}
 return yes;}
 // Whether the slice in place j goes into a record, a tuple, an enum or a list, also as one arm of an if.
 D __noinline__ bool lodges(int j){
 if(!types.isSlice(base(node(j).ty)))return false;
 for(int n=0;n<64;n++){
 const int up=abs(role[j]);if(!up)return false;
 const Node&v=node(up);
 switch(v.op){
 case Build:case Tuple:case Vector:case Variant:return true;
 case Set:return v.b==j;
 case Call:{
 const int c=callee(v),at=position(up,j);if(c<0||at<0)return false;
 if(d[c].tag==Enum)return true;
 int q=0;for(int z=argument(up,0);z&&q<63;z=argument(up,z),q++)if(q!=at&&d[c].muts>>q&1)
 if(const int ty=base(node(z).ty);!types.isSlice(ty)&&holds(*this,ty,true))return true;
 return false;}
 case Match:if(v.a==j)return false;break;
 case If:case Block:case Default:case Typed:case Move:break;
 default:return false;}
 j=up;}
 return true;}
 // Of the items w in yonder, those that are changed when place p of local id, which node j names, is written or lent to be
 // written: what was got from a record is changed through a slice of that record, in whatever local that slice is by now.
 D __noinline__ U reached(int j,int m,const Place&p,U w){
 const int id=p.root;const bool write=m==SubUse,row=types.isSlice(base(h->locals[id].ty)),through=p.index||!write;U out=0;
 if(!through)return 0; // the record itself
 for(;w;w&=w-1){
 const int q=__ffsll(w)-1;const U bit=w&-w;const Item&i=item(q);const int of=root(lender(i));
 if(i.holder==id){ // the same memory in the hands of another
 // What is done through a record or a list later is not followed, so none of the others outlives that it is put there.
 if(m!=SubUse&&m!=Lend&&!lodges(j))continue;
 const Place t=behind(i);
 for(U o=yonder;o;o&=o-1)if(const Item&z=item(__ffsll(o)-1);z.holder!=id&&root(lender(z))==of&&overlap(behind(z),t))out|=o&-o;
 continue;}
 if(m!=SubUse&&m!=Lend&&m!=Keep)continue;
 Place to=p;
 const Place t=behind(i);
 if(id<self->count&&id!=of){
 if(!row||m==Keep||!(self->muts>>id&1)||gotten(of,id)<0)continue;
 if(!replaced(of,id,i.creator,t))out|=bit;continue;}
 if(id!=of){
 if(const int ty=base(h->locals[id].ty);number(ty)||ty==Bool)continue;
 const int at=gotten(id,of);if(at<0)continue; // at is a place in this tree
 if(!at){out|=bit;continue;}
 to=place(at);for(int k=0;k<p.n&&to.n<6;k++)to.part[to.n++]=p.part[k];}
 if(!overlap(to,t))continue;
 slicewise=true;if(write||m==Keep||of<self->count||!spared(j,to,bit,&t))out|=bit;slicewise=false;} // of a parameter, no call may get it, as in Blood
 return out;}
 D __noinline__ void access(int j,int m){
 int id=root(j),x=node(j).pos;
 if(yonder&now.held&&(m==SubUse||m==Lend||m==Keep||lodges(j)))now.stale|=now.held&reached(j,m,place(j),yonder&now.held);
 if(!((roots|holders)>>(id&63)&1))return;
 Place p=place(j);U over=0,same=0,above=0,below=0,mine=0;
 for(U w=live(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(e[q].holder==id)mine|=bit;
 if(e[q].place.root!=id)continue;
 bool in=covers(p,e[q].place),out=covers(e[q].place,p);
 if(in)below|=bit;
 if(out&&!in)above|=bit;
 if(in&&out)same|=bit;
 if(in||out)over|=bit;}
 bool write=m==SubUse;if(write)pending=0;
 // A linear part that is set again is owed again. One that was not given away would be lost.
 if(write&&p.n){
 for(U w=below&owed;w;w&=w-1){U bit=w&-w;if(now.held&bit)fail(17,x);now.held|=bit;now.bound|=bit;now.failing&=~bit;}
 below&=~owed;above&=~owed;over&=~owed;}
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
 if(write&&aux(j))for(U w=mine&hard;w;w&=w-1)if(const U bit=w&-w;!(item(__ffsll(w)-1).flags&Lent)){ // see replaces()
 mine&=~bit;now.stale&=~bit;now.named&=~bit;now.held&=~bit;now.used&=~bit;now.bound|=bit;}
 if(mine&brief)mine&=~apart(mine&brief,p,write);
 // Beside a view of a local that has ended not even a number can be read, as in Blood.
 if(!write&&m!=Lend&&(now.stale&mine||(mine&&inner>=0))){const U near=beside(j,mine);reads|=near&brief&~now.bound;mine&=~(near&~ended);}
 if(U old=now.stale&mine)if(old&~pending||!early(j))fail(13,x);
 if(now.named&mine)suspects(now.named&mine,x);
 reads|=mine&~now.bound;truly|=mine&~now.bound;}
 if(now.named&&(!write||p.n))rereads(id,over);
 if(inner>=0&&p.n&&(write||m==Lend))changes(id);
 if(write&&p.index&&mine&now.held&&shares(j))claim(mine,true,x);
 if(write&&p.index){now.stale|=now.held&over;return;} // some element, so nothing is known to be replaced
 if(write){
 now.stale|=now.held&(above|(below&(now.used|now.named)&~sourced));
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
 if(spoilt){pending=m==Lend&&!(spoilt&now.stale)?spoilt:0;lentAt=j;}
 now.stale|=spoilt;
 if(node(j).op==Range)return;
 claim(mine,m==Lend,x);
 if(!takes)return;
 now.gone|=same&~lent;
 if(U w=same&~lent)for(int in=literalOf(j);w;w&=w-1)e[__ffsll(w)-1].inside=in;
 if(owed&now.held&&(linear(ty)||taskList(ty)))for(int q=0;q<count;q++)if(owed>>q&1){
 // Consuming what a pattern names in a linear value consumes that value, but not when it was matched in a part.
 // A name for a part, or for the whole, stands for the same part of its lender.
 const Place&o=e[q].place;bool whole=item(q).flags&Whole,his=o.root==id&&(whole?covers(p,o):overlap(p,o));
 for(int z=h->scope[id]-1;z>=0&&!his;z=items[z].next)if(root(lender(items[z]))==o.root){
 int by=node(items[z].creator).op;
 if(by!=Let&&by!=Assign){his=!step(node(lender(items[z])).op);continue;}
 Place y=place(lender(items[z]));for(int k=0;k<p.n&&y.n<6;k++)y.part[y.n++]=p.part[k];
 his=whole?covers(y,o):overlap(y,o);}
 if(his){now.held&=~(1ull<<q);now.bound|=1ull<<q;}}}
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
 if(yonder&&(m==Lend||m==SubUse)&&isPlace(j))hit|=reached(j,m,p,yonder);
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
 {const U over=uses&leaving;now.held&=~over;now.stale&=~over;now.used&=~over;now.bound|=over;} // written over, see mends()
 rereads(now.named&uses);
 U all=spoils(node(z).a)&now.held;
 if(moves&used)fail(11,node(z).pos);
 used|=uses;if(runs)given|=moves;
 if(all&read||now.stale&views)fail(13,node(z).pos);
 suspects(now.named&views,node(z).pos);
 read|=views;spoilt|=all;}
 now.stale|=spoilt;now.gone|=given;if(spoilt|given)pending=0;}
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
 if(e[__ffsll(w)-1].place.root==root(at)){now.held&=~(w&-w);now.bound|=w&-w;}}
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
 // Without carried(), which needs room and one group:
 // At this assignment a range may still show storage selected on the
 // preceding iteration. lend() saw only lenders earlier in source order.
 // A slice declared in the loop starts with fresh lenders on each pass.
 D __noinline__ bool loopRange(int q){
 for(int k=inner;k>=0;k=frames[k].outer){
 Frame&f=frames[k];
 if((f.kind==LoopFrame||f.kind==DrainFrame)&&item(q).place>=f.start&&
    e[q].born<unsigned(f.start))return true;}
 return false;}
 static constexpr int Rounds=8; // for all loops of a group together, so nested ones do not multiply
 U late;int rounds;bool over; // late: the items that are Late. rounds: how often a loop was walked again. over: too often
 // The late items made at node j stay only if their source has the same lender here.
 D __noinline__ void lates(int j){
 for(U w=late&now.held;w;w&=w-1){
 int q=__ffsll(w)-1,z=0;if(e[q].creator!=j)continue;
 int from=item(q).next;while(z<count&&(order?order[low+z]:low+z)!=from)z++;
 if(z==count||!(now.held>>z&1)){U bit=w&-w;now.held&=~bit;now.used&=~bit;now.out&=~bit;}}}
 // The views that node j puts into a parameter: only those that their source has here. When that is followed in
 // another group, it counts as having them. A call may not put one there, even if it is written over later.
 D __noinline__ void escape(int j){
 for(U w=(near?near[64+(j&63)]:every())&leaving&now.held;w;w&=w-1){
 const int q=__ffsll(w)-1,from=int(unsigned(item(q).flags)>>SourceAt)-1;if(e[q].creator!=j)continue;
 if(from>=0){
 int z=0;while(z<count&&(order?order[low+z]:low+z)!=from)z++;
 if(z<count&&!(now.held>>z&1)){U bit=w&-w;now.held&=~bit;now.used&=~bit;now.out&=~bit;continue;}}
 if(node(j).op==Call)fail(14,node(j).pos);}}
 // A pass of a loop over a list, or any other For, begins.
 D void pass(Node&up,int j){
 if(up.op==ForIn)created(j);
 // Exhaustion happens before binding an item, including on an empty input.
 Frame&loop=frames[top-1];loop.exit.join(now);
 if(up.op==ForIn){
 U before=now.held;
 for(int q=first(up.a);q<=up.a;q++)if((node(q).op==PatBind||node(q).op==PatField)&&node(q).b)declare(node(q).b-1,q);
 // Leaving early discards the remaining items even if this one was consumed.
 if(now.held&owed&~before){loop.kind=DrainFrame;loop.start=first(up.a);}}
 if(late)lates(j);}
 // Loop v ends. Whether its body must be walked again, now with the views that it assigned to locals from
 // outside and that come round. Each time at least one more is held at the start.
 D __noinline__ bool again(Node&v){
 Frame&f=frames[top-1];U more=(f.back.held|now.held)&hard&~owed&~f.saved.held;
 if(!more||f.kind!=LoopFrame)return false;
 for(U w=more;w;w&=w-1){
 Entry&i=e[__ffsll(w)-1];bool keep=i.holder>=0&&node(max(i.creator,0)).op==Assign&&i.born<unsigned(f.start);
 if(keep&&v.op==Loop)for(int z=v.a;z;z=node(z).next)keep&=node(z).c-1!=i.holder;
 if(!keep)more&=~(w&-w);}
 if(!more)return false;
 if(rounds==Rounds){over=true;return false;}
 rounds++;f.saved.held|=more;f.saved.used|=more;f.saved.stale|=(f.back.stale|now.stale)&more;
 now=f.saved;now.fresh=now.bound=0;
 if(v.op==ForIn||v.op==For)pass(v,v.b);
 return true;}
 D void flow(int group){
 start(group);rounds=0;over=false;late=0;int used=0;
 if(comes)for(int q=0;q<count;q++)if(item(q).flags&Late)late|=1ull<<q;
 if(inside&&!r->error)enter(BodyFrame,from);
 for(int j=from;j<=to&&!r->error;j++){
 for(int q=(ctx[j]>>4&255)>>used;q&&!r->error;q>>=2){enter(q&3,j);used+=2;if(!r->error)frames[top-1].opened=used;}
 used=0;if(r->error)return;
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
 int id=v.c-1;if(id<0||(!yonder&&!((roots|holders)>>(id&63)&1)))break;
 pending=0;
 for(U w=yonder&now.held;w;w&=w-1)if(root(lender(item(__ffsll(w)-1)))==id)now.stale|=w&-w;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(owed&bit){if(e[q].place.root==id){if(now.held&bit)fail(17,v.pos);now.held|=bit;now.bound|=bit;}continue;}
 if(e[q].place.root==id){
 // Rebinding a local slice leaves its old range pointing at the same
 // bytes. Writes through the slice still go through access().
 if((now.held&(now.used|now.named)&bit&~sourced)&&
    (!(item(q).flags&SliceRange)||((blunt||n>64)&&inner>=0&&loopRange(q))))now.stale|=bit;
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
 case TaskGroup:if(v.b)raises(v.pos);break;
 case Propagate:raises(v.pos);break;
 case Using:if(provideRaises(j,false))raises(v.pos);break;
 case Provide:for(int z=v.a;z;z=node(z).next)if(provideRaises(z,true)){raises(v.pos);break;}break;
 case CallOf:case Call:if(now.stale)arguments(j);if(makers>>(j&63)&1)created(j);break;
 case Break:if(inner>=0){if(frames[inner].kind==DrainFrame)fail(17,v.pos);ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner&&frames[inner-1].kind==ElseFrame?inner-1:inner].exit.join(now);}dies();break;
 case Continue:if(inner>=0){ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner].back.join(now);}dies();break;
 case If:case ForElse:frames[top-1].exit.join(now);now=frames[--top].exit;
 if(v.op==If&&now.held&brief)expire(now,first(v.a),v.a); // what `if move a is .Some(b)` declared
 break;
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
 if(loops&&again(v)){used=frames[top-1].opened;j=frames[top-1].start-1;continue;}
 if(frames[top-1].kind==DrainFrame)ends(frames[top-1].start,v.pos);
 if(brief){ // the items of `for a in move b` end with their pass
 Frame&f=frames[top-1];int from=first(v.a);
 expire(now,from,v.a);expire(f.back,from,v.a);expire(f.exit,from,v.a);if(top>1&&frames[top-2].kind==ElseFrame)expire(frames[top-2].exit,from,v.a);}
 for(int q=0;q<count;q++)if(e[q].creator==v.b&&e[q].holder==LoopSource){
 Frame&f=frames[top-1];U bit=1ull<<q;
 // The list may change on a way that leaves the loop, when each item was a copy. A way back needs the list.
 bool copy=node(v.b).op!=Mut&&givesCopies(node(v.b).ty);
 if(top>1&&frames[top-2].kind==ElseFrame){Flow&o=frames[top-2].exit;if(!copy&&o.stale&bit)fail(13,v.pos);o.held&=~bit;}
 if((now.stale|f.back.stale|(copy?0:f.exit.stale))&bit)fail(13,v.pos);
 f.exit.held&=~bit;f.back.held&=~bit;now.held&=~bit;}
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case Loop:
 if(loops&&again(v)){used=frames[top-1].opened;j=frames[top-1].start-1;continue;}
 // Every way back gives the values of the loop anew.
 for(int z=v.a;z;z=node(z).next)for(U w=about(node(z).c-1);w;w&=w-1){
 int q=__ffsll(w)-1;
 if(e[q].place.root==node(z).c-1)frames[top-1].back.gone&=~(1ull<<q);
 if(e[q].holder==node(z).c-1)frames[top-1].back.stale&=~(1ull<<q);}
 [[fallthrough]];
 case While:case For:
 if(v.op!=Loop&&loops&&again(v)){used=frames[top-1].opened;j=frames[top-1].start-1;continue;}
 if(v.op==While&&(now.held&(owed|brief)))ends(frames[top-1].start,v.pos);
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case TaskFork:case Closure:
 if(U gone=frames[top-1].saved.gone&~joint)emptied(gone,frames[top-1].start,j);
 spent=0;moved=taken(j);
 // What it changes stays changed for the views made outside.
 {Flow&o=frames[top-1].exit;U spoilt=(now.stale&~now.bound)|(o.stale&~o.bound)|(frames[top-1].back.stale&frames[top-1].saved.held),normal=(now.gone|o.gone)&moved,kept=(now.held|o.held)&leaving;
 inner=frames[top-1].outer;leave(v.pos,false);now.held|=kept;now.stale|=spoilt;pending=0;now.gone|=normal;now.held&=~spent;now.bound|=spent;
 if(v.op!=Closure||!escapes(j,frames[top].back))now.gone|=moved;}
 captured(v.pos);break;
 case Rule:if(v.b){
 // Checked at every normal exit, on what is left then.
 U uses=needs&~owed;inner=frames[top-1].outer;leave(v.pos,false);after|=uses;}break;
 case Defer:{
 // The action runs at the end of the block: remember its uses, and undo its moves.
 U uses=needs&~owed&~leaving,spent=frames[top-1].saved.held&~now.held&owed;
 if(leaving){
 if(U out=escaping(now.held&~frames[top-1].saved.held))fail(out&lasting?13:14,node(item(__ffsll(out)-1).place).pos);
 uses|=mends(v.a);}
 U before=frames[top-1].needs;inner=frames[top-1].outer;leave(v.pos,false);needs=before; // needed when it runs
 if(v.b)now.failing|=uses|spent;else{now.later|=uses;now.held&=~spent;}
 node(j).c=(int)uses;node(j).ty=(int)(uses>>32);
 // A jump out of a frame runs it too.
 defers(v);break;}}
 if(late)lates(j);
 if(leaving&&(v.op==Call||v.op==Assign||v.op==Set))escape(j);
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
 pass(up,j);break;}}}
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
 int*since,*last,*stmt,*begins;bool delays; // delays: there is a deferred action
 D __noinline__ bool plan(){
 int nodes=h->nn+1,nl=h->nl,have=h->ops+1-2*nodes-answersRoom(nodes)-5*n;
 if(have<n+2*nl+2*nodes)return false;
 // since, last: where a local is declared and last named. since is -1 when it matters everywhere.
 // stmt: the statement around a node, but for a statement the block it is in. begins: where a statement begins, else 0.
 since=(int*)(items+n)+n;last=since+nl;stmt=last+nl;begins=stmt+nodes;order=since-n;delays=false;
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
 case Defer:case Rule:delays|=v.op==Defer;for(int q=first(j);q<j;q++)if(node(q).op==Var&&node(q).b)since[node(q).b-1]=-1;break;}}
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
 for(int q=0;q<n;q++)if(opens(items[q]))order[to++]=q;
 paired=to<=64;
 // range() costs much, so it is asked once: what has one is listed from the end on, the last item first.
 int back=n;
 for(int q=n-1;q>=0;q--)if(!opens(items[q])&&range(q,a,b))order[--back]=q;
 const int narrow=back;
 for(int late=0;late<2;late++)for(int q=0,z=narrow;q<n;q++){ // Escapes and Origin together, see escape()
 if(z<n&&order[z]==q){z++;continue;}
 if(!opens(items[q])&&!(items[q].flags&(Escapes|Origin))==late)order[to++]=q;}
 return true;}
 D int around(int j){return begins[j]?j:stmt[j];}
 // The statement in the same block that writes over what item i put into a parameter, if all that lies between the two can
 // be followed without the rest of the function. Else 0.
 D __noinline__ int replacedAt(const Item&i){
 const int j=i.creator;if(delays||(i.flags&Escapes&&unsigned(i.flags)>>SourceAt)||!begins[j])return 0;
 const Place to=storedAt(i);if(to.index)return 0;
 int s=node(j).next;
 for(;s;s=node(s).next){
 if(s-j>1024)return 0;
 const Node&v=node(s);if(v.op==Assign&&v.c-1==i.holder)break;
 if(v.op==Set&&root(v.a)==i.holder)if(Place o=place(v.a);!o.index&&covers(o,to))break;}
 for(int q=j;q<s;q++)if(node(q).op==Break||node(q).op==Continue)return 0;
 return s;}
 // The nodes a..b between which item q matters, or false when that is most of the function.
 D __noinline__ bool range(int q,int&a,int&b){
 Item&i=items[q];if(i.holder==Owed||i.flags&(Joint|Origin))return false;
 int id=root(lender(i));
 if(i.flags&Escapes){
 if(i.flags&Lasting)return false; // what follows may change the lender
 b=replacedAt(i);if(!b||(id>=0&&since[id]<=0))return false;
 a=first(i.creator);if(id>=0){a=min(a,since[id]);b=max(b,last[id]);}
 return b-a<=h->nn/8;}
 if(id<0||since[id]<=0)return false;
 a=since[id];b=max(last[id],max(i.place,i.creator));if(i.creator>0)a=min(a,i.creator);
 if(i.holder>=0){if(since[i.holder]<=0)return false;a=min(a,since[i.holder]);b=max(b,last[i.holder]);}
 return b-a<=h->nn/8;}
 // One group. Before the first item comes to be there is nothing to follow, and nothing after the last use of
 // all its locals. So walk only the statements of the function's own block in between.
 D __noinline__ void trim(){
 if(deferred||node(h->root).op!=Block)return;
 int a=h->nn,b=0;bool open=!until;
 for(int q=0;q<n;q++){
 Item&i=items[q];int id=i.holder==Owed?-1:root(lender(i));if(i.holder==Owed||i.place<=0||id<0)return;
 a=min(a,i.creator>0?min(i.creator,i.place):i.place);b=max(b,max(i.creator,i.place));
 open|=(id<self->count&&self->muts>>id&1)||i.flags&Escapes; // must be whole at every exit
 if(until){int x=until[id],y=i.holder>=0?until[i.holder]:0;open|=x<0||y<0;b=max(b,max(x,y));}}
 int begin=1,z=node(h->root).a;
 for(;z&&z<a;z=node(z).next)begin=z+1;
 from=begin;
 if(open)return;
 while(z&&z<b)z=node(z).next;
 if(z)to=z;}
 // Whether item i stands for what lies behind a slice that can be written. Two of one record may be the same memory, so all
 // of them have to be in one group. When they are not paired like that, they stand for the record as any other loan does.
 bool paired;
 D static bool opens(const Item&i){return (i.flags&(Beyond|Escapes))==Beyond&&(i.flags>>SourceAt&3)<3;}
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
// Marks each record of the request that holds a function, a view or a declared view, see holds(). Like above, a record has
// a list of those that name it, and whoever marks it first goes on to them, so each is passed once for each mark.
// edges[0].x counts the links. An odd link leads through a slice: behind one only functions count.
// After an error a declaration may be incomplete: a field whose name is there twice is counted, but its type is not written.
KERNEL void holdingGraph(Job g,int2*graph,int room){
 const int n=g.r->nf-g.base;int2*const edges=graph+2*n;
 if(!threadIdx.x)edges[0]={0,0};
 for(int i=threadIdx.x;i<n;i+=blockDim.x)graph[i]=graph[n+i]={0,0};
 __syncthreads();
 for(int i=threadIdx.x;i<n;i+=blockDim.x){
 const int self=g.base+i;Decl&v=g.d[self];
 if(g.r->error||(g.keeps()&&v.failure))continue;
 const int parts=v.tag==Struct?v.count:v.tag==Enum?v.arity:v.tag==Refined?1:0;
 unsigned found=(v.tag==Struct||v.tag==Enum)&&v.views?1u<<Views|1u<<Declared:0;
 for(int j=0;j<parts;j++){
 int todo[24],open=0;todo[open++]=v.tag==Enum?v.params[j]:v.types[j]; // negative: behind a slice
 while(open){
 int q=todo[--open];bool lent=q<0;q=abs(q);if(q<Named)continue;
 const int k=g.types.kind(q);
 if(!k){
 const int id=q-Named;if(id>=g.r->nf||id==self)continue;
 if(id<g.base){const unsigned known=unsigned(g.d[id].facts>>38)&7;found|=lent?known&1u<<Functions:known;continue;}
 const int link=1+atomicAdd(&edges[0].x,1);
 if(link>=room){g.fail(8,v.name);break;}
 edges[link]={2*i+lent,atomicExch(&graph[id-g.base].x,link)};continue;}
 if(k==FnOf||k==BareFnOf||k==Failing){found|=1u<<Functions;continue;}
 if(k==SliceOf){found|=1u<<Views;lent=true;}
 if(k==Instance&&!lent)for(int z=g.types.b(q);z;z=g.types.b(z))if(g.types.kind(g.types.a(z))==SliceOf)found|=1u<<Declared;
 if(open>22){found=7;break;} // nested too deep to tell
 const int sign=lent?-1:1;
 if(const int b=g.types.b(q);b>=Named&&k!=ArrayOf&&k!=SimdOf)todo[open++]=sign*b;
 todo[open++]=sign*g.types.a(q);}}
 graph[n+i].x=found;}
 for(int what=Functions;what<=Declared;what++){
 __syncthreads();
 for(int i=threadIdx.x;i<n;i+=blockDim.x)if(graph[n+i].x>>what&1){
 int stack=-1;
 auto push=[&](int id){if(!(atomicOr(&g.d[g.base+id].facts,holdsBit(what))&holdsBit(what))){graph[id].y=stack;stack=id;}};
 push(i);
 while(stack>=0){
 int link=graph[stack].x;stack=graph[stack].y;
 for(;link;link=edges[link].y)if(what==Functions||!(edges[link].x&1))push(edges[link].x>>1);}}}}
// The walk itself, and once more, exact, when the first one leaves a doubt. That it calls itself also keeps its
// registers apart from those of the functions below it: as a loop, own took twice as many.
D __noinline__ void ownWalk(Owner&o,U&found,int part){
 Job&g=o;Function*h=o.h;const int room=o.room;int*const until=o.until;
 o.split=false;o.usage();o.collect();if(o.split&&!g.r->error)o.handedOut();if(o.borrows&&!g.r->error)o.carried();if(o.mixed&&!g.r->error)o.crossed();
 o.order=nullptr;o.paired=o.n<=64;bool many=o.n>64&&!g.r->error&&o.plan();
 if(!g.r->error){
 // Every group is walked, so that the first error does not depend on what shares a group.
 o.failed=0;
 for(int base=0;base<o.n&&o.failed!=8&&o.failed!=ShortBody;base+=64){
 o.from=1;o.to=h->nn;o.inside=false;if(many)o.window(base);else if(o.n<=64)o.trim();
 o.flow(base);
 if(o.over&&!o.blunt&&!g.r->error){o.blunt=true;o.flow(base);} // see loopRange()
 if(g.r->error){o.failed=g.r->error;g.r->error=0;}}
 g.r->error=o.failed;
 if(h->owns&2&&!o.failed){
 for(int j=1;j<=h->nn&&!g.r->error;j++)if(o.node(j).op==Call||o.node(j).op==CallOf)o.formals(j);
 for(int j=1;j<=h->nn&&!g.r->error;j++)o.made(j);}}
 if(!g.r->error||g.r->error==8||g.r->error==ShortBody||!o.doubt||o.exact)return;
 // A long main is checked beside the others, whose trees may not be there yet. Then the request runs again.
 if(part==Main){atomicOr(&g.r->shared->features,Doubtful);return;}
 found=0;g.r->error=0;
 // The first walk kept the uses of each deferred action in its c and ty, see flow(). The second reads ty as a type
 // again, a parent before its children, so all of them go back to what resolve left.
 for(int j=1;j<=h->nn;j++)if(Node&v=o.node(j);v.op==Defer){v.c=0;v.ty=Unit;}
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
// Whether all that function d does is to return its only parameter, which it was given by `move`. That uses up
// any value exactly once, also a linear one, so there is nothing to walk over.
D inline bool handsBack(const Decl&d,const Function&h){
 if(h.owns!=1||d.tag!=Fn||d.count!=1||!(d.moves&1)||d.muts||d.views||d.ret!=d.types[0]||d.ret>=Composite||d.ret==Str)return false;
 const Node&v=h.tree[h.root];if(v.op!=Block||!v.a)return false;
 const Node&o=h.tree[v.a];return o.op==Var&&o.b==1&&!o.next;}
// What function i gives the walk to do. 0: nothing. 1: only the result of an impl. 2: its body.
D inline int duty(const Job&g,int i){
 const Decl&d=g.d[i];
 // Most functions end here, so what they are asked is read at once and not one after the other.
 const int owns=g.f[i].owns;
 if(!owns&(d.tag!=Fn|(d.owner<0&!d.moves)))return 0;
 if(!d.code()||(g.keeps()&&d.failure))return 0;
 if(owns)return handsBack(d,g.f[i])?d.owner>=0&&g.d[d.owner].tag==Impl:2;
 if(d.tag!=Fn)return 0;
 // An unused move parameter may still owe a nested payload even when
 // lowering saw no ownership operation in the body.
 for(U mask=d.moves;mask;mask&=mask-1){
 int ty=d.types[__ffsll(mask)-1];
 if(ty>=Composite||(ty>=Named&&ty<Open&&(g.d[ty-Named].tag==Enum||g.d[ty-Named].facts&HasLinear)))return 2;}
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
