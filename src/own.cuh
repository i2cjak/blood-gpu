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
// local. Yield: returned. Blend: one branch of a value whose other branch is fresh.
enum Usage{ReadUse,SubUse,FieldUse,Strict,Keep,Soft,Yield,BindUse,Force,Lend,PatUse,Blend,Peek,Unused};
// Joint: the holder views one of several places, whichever branch ran.
// Lent: an item of `for q in mut p`, or what a call shows of a mut argument. Changing it changes p in place.
constexpr int Inside=1<<30; // see Owner::plan
// Ranged: a range of a slice. It may not be written, whatever it is a range of.
enum {HardView=1,ElementView=2,Joint=4,Lent=8,Ranged=16};
// Holders that are not locals. Owed: a linear local that must be consumed. Its place is
// the node that binds it, or -1-parameter.
constexpr int Moved=-1,LoopSource=-2,Owed=-3;
// An ElseFrame lies below the frame of a for loop with an else and collects what breaks out.
enum {LoopFrame=1,BodyFrame,TryFrame,BranchFrame,ElseFrame};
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
struct Frame{Flow saved,exit,back;U needs,reads,spoils;int kind,start,outer;}; // outer: the loop, defer or closure around it, or -1
// took: where the holder was consumed, or -1. suspect: where the holder was used after the lender was named, or 0.
// named: where that was. read: the lender is read again after that, so it was only copied. whole: more than this place was named.
struct Entry{int holder,creator,took,suspect,named;bool read,whole;Place place;};
// What Decl::facts keeps, each once it is known. Below Known: see stores().
constexpr U Known=1ull<<32,Sound=1ull<<33,AllBits=1ull<<35; // the bit above the last two: known not to be so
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
 D Node&node(int j){return h->tree[j];}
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
 if(kind==FnOf||kind==SimdOf)return true;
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
 for(int q=0;q<count;q++)if(!walk(parts[q],all,&here,level+1)){if(!r->error)atomicOr(&v.facts,no);return false;}
 atomicOr(&v.facts,yes);return true;}
 // The type parameters whose values lie in a value of type ty, a bit each, and 16 bits further up those
 // that lie in it or behind a slice in it. A parameter that no field uses is in neither.
 // open: the declarations being worked out, or null.
 D __noinline__ unsigned stores(int ty,Learning*open=nullptr,int level=0){
 if(ty<Composite)return param(ty)?0x10001u<<(ty-Param):0;
 if(far(level,open))return 0;
 int kind=types.kind(ty);unsigned set=0;
 if(kind==TupleOf){for(int q=types.a(ty);q;q=types.b(q))set|=stores(types.a(q),open,level+1);return set;}
 if(kind==Instance){
 unsigned held=storedBy(types.a(ty)-Named,open);
 for(int q=types.b(ty);q;q=types.b(q),held=held>>1&0x7fff7fff)if(held&0x10001)set|=stores(types.a(q),open,level+1)&(held&1?~0u:Behind);
 return set;}
 if(kind==SliceOf)return stores(types.a(ty),open,level+1)&Behind;
 if(kind!=OptionOf&&kind!=ResultOf&&kind!=ArrayOf)return 0;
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
 return kind==SliceOf||kind==FnOf||kind==SimdOf||(kind==ArrayOf&&plain(types.a(ty)));}
 // What the caller lent, passed to a move parameter without `move`, needs a type known to be copied.
 D bool unwritten(int j){
 int id=root(j);return id<self->count&&!(self->moves>>id&1)&&role[j]<0&&node(-role[j]).op==Call&&(types.isSlice(node(j).ty)||stores(node(j).ty)&Behind);}
 D __noinline__ bool linear(int ty,int level=0){return !level&&remembers(ty)?recall(ty,4):linearAll(ty,level);}
 D bool linearAll(int ty,int level){
 int kind=types.kind(ty);
 if(kind&&far(level))return false;
 if(kind==OptionOf||kind==ArrayOf)return linear(types.a(ty),level+1);
 if(kind==TupleOf)for(int q=types.a(ty);q;q=types.b(q))if(linear(types.a(q),level+1))return true;
 if(kind==Instance)ty=types.a(ty);
 return ty>=Named&&ty<Open&&d[ty-Named].flags&Linear;} // from Open on it is a literal without a type yet
 D Place where(const Item&i){
 if(i.holder!=Owed)return place(i.place);
 int id=-1-i.place;if(id<0)id=node(i.place).op==Let?node(i.place).c-1:node(i.place).b-1;
 return {id,0,{},false};}
 D bool readOnly(int id){return id<self->count&&!((self->muts|self->moves)>>id&1);}
 D void add(int holder,int at,int creator,int flags){
 if(n>=room&&until){until=nullptr;room+=(h->nl+4)/5;}
 if(n>=room){fail(8,self->name);return;}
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
 Node&v=node(j);int down=v.a;
 if(v.op==Call)down=v.b>0?v.b:v.a;
 else if(v.op==TypeName)down=0;
 else if((v.op==Provide||v.op==Build)&&!down)down=v.b;
 else if(v.op==ParamDecl||v.op==Empty||v.op==Literal||v.op==Part||v.op==Var)down=0;
 else if((v.op==Loop||v.op==Rule||v.op==Contract)&&!down)down=v.b;
 else if(v.op==Closure)down=v.b;
 if(down<=0)return j;
 j=down;}}
 // The declaration a call runs, or -1. With b -1 it is a std.sys service, whose number is in c.
 D int callee(const Node&v){return v.op==Call&&v.b!=-1?v.c-1:-1;}
 // A call on a receiver passes it as the first argument.
 D int receiver(const Node&v){
 if(v.b<=0)return 0;
 int n=1;for(int z=v.a;z;z=node(z).next)n++;
 return n==d[v.c-1].count&&d[v.c-1].tag==Fn?v.b:0;}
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
 return op==Move||op==Call||op==CallOf||op==Build||op==Tuple||op==Vector||op==Gather||op==Variant||(op==Propagate&&root(strip(node(j).a))<0);}
 // The first node that a loop, closure, rule or deferred action v runs more than once or at another time, else 0.
 D int body(const Node&v){
 switch(v.op){
 case For:case ForIn:return v.b+1;
 case While:case Defer:return first(v.a);
 case Loop:case Closure:return first(v.b);
 case Rule:return v.b?first(v.b):0;}
 return 0;}
 // Whether this match takes a linear struct apart in every arm. That consumes it, unless it only
 // shows a parameter to read.
 D bool opened(const Node&v){
 if(!linear(node(v.a).ty)||(node(v.a).op==Var&&readOnly(root(v.a))))return false;
 for(int z=v.b;z;z=node(z).next)if(node(node(z).b).op!=PatStruct)return false;
 return true;}
 // A linear value taken apart by pattern j needs a name for each of its linear parts.
 D __noinline__ void parts(int j,int ty){
 Node v=node(j);ty=base(ty);
 if(v.op==PatTuple&&types.kind(ty)==TupleOf){
 for(int z=v.a,q=types.a(ty);z&&q;z=node(z).next,q=types.b(q))
 if(node(z).op!=PatBind&&linear(types.a(q)))fail(17,v.pos);
 return;}
 if(types.kind(ty)==Instance)ty=types.a(ty);
 if(v.op!=PatStruct||ty<Named||ty>=Open)return;
 Decl&s=d[ty-Named];
 for(int q=0;q<s.count;q++)if(linear(s.types[q])){
 int z=v.a;while(z&&!same(node(z).pos,s.fields[q]))z=node(z).next;
 if(!z||(node(z).a&&node(node(z).a).op!=PatBind))fail(17,v.pos);}}
 // Pass 1.
 D void usage(){
 for(int j=0;j<=h->nn;j++)ctx[j]=role[j]=0;
 if(until)for(int j=0;j<h->nl;j++)until[j]=0;
 int deep=0;bool late=false; // of the outermost body around j
 auto name=[&](int id,int j){if(until&&id>=0&&(late||!until[id]))until[id]=deep?-1:j;};
 put(h->root,Yield);
 for(int j=h->nn;j>0;j--){
 if(int ty=base(node(j).ty);ty!=node(j).ty)node(j).ty=ty;
 Node v=node(j);int m=mode(j),about=aux(j);
 if(j<deep){deep=0;late=false;}
 if(!deep&&(deep=body(v)))late=v.op==Defer||v.op==Rule;
 // A slot for a view takes what any branch shows, so nothing blends.
 if((v.op==If||v.op==Match)&&(m==BindUse||m==Yield)&&leaves(j)==3&&!types.isSlice(v.ty)&&!(m==Yield?self->views>>ViewResult:node(about).op==Let&&node(about).c&&annotated(node(about).c-1)))m=Blend;
 switch(v.op){
 case Var:name(v.b-1,j);break;
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))name(h->ir[q-1].a,j);break;
 case Block:for(int z=v.a;z;z=node(z).next){if(!node(z).next)role[z]=-j;put(z,node(z).next?Unused:m,about);}break;
 case If:role[v.a]=role[v.b]=j;role[v.c]=-j;put(v.b,m,about);put(v.c,m,about);break;
 case Match:
 // A tuple written as the subject is matched part by part, unless an arm names all of it.
 role[v.a]=j;if(node(v.a).op==Tuple){
 bool whole=false;for(int z=v.b;z;z=node(z).next)whole|=node(node(z).b).op==PatBind;
 put(v.a,whole?Strict:SubUse);}
 else if(opened(v)){put(v.a,Force);for(int z=v.b;z;z=node(z).next)parts(node(z).b,node(v.a).ty);}
 else put(v.a,Peek);
 for(int z=v.b;z;z=node(z).next){role[node(z).a]=-j;put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Is:put(v.a,Peek);put(v.b,PatUse,v.a);break;
 case LetPat:put(v.a,PatUse,j);put(v.b,node(v.a).op==PatWild?Unused:linear(node(v.b).ty)?Force:Peek);if(mode(v.b)==Force)parts(v.a,node(v.b).ty);if(v.c)role[v.b]=j;break;
 case ForIn:put(v.a,PatUse,j);put(v.c,Unused);role[v.b]=j;break;
 case PatTuple:
 if(node(about).op==Tuple&&mode(about)!=Strict){
 for(int z=v.a,q=node(about).a;z&&q;z=node(z).next,q=node(q).next){
 put(z,PatUse,q);
 if(node(q).op==Tuple&&node(z).op==PatBind)put(q,Strict);}
 break;}
 case PatVariant:case PatOr:case PatStruct:case PatField:
 for(int z=v.a;z;z=node(z).next)put(z,PatUse,about);
 break;
 case Let:put(v.a,BindUse,j);break;
 case Assign:put(v.a,node(v.a).op==Range?BindUse:Soft,j);break;
 case Set:
 for(int z=v.a;step(node(z).op)||node(z).op==Var;z=node(z).a)put(z,SubUse);
 role[v.b]=-j;put(v.b,Strict);break;
 case Return:put(v.a,Yield);break;
 case Break:put(v.a,Soft);break;
 case Continue:for(int z=v.a;z;z=node(z).next)put(z,Soft);break;
 case Provide:put(v.b,m,about);break;
 case Typed:role[v.a]=-j;put(v.a,m,about);break;
 case Default:role[v.a]=j;role[v.b]=-j;put(v.b,m,about);put(v.a,m==Blend||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Propagate:put(v.a,m==Blend||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Try:
 role[v.a]=j;if(v.c)open(v.a,TryFrame);put(v.a,m,about);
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
 case Mut:put(v.a,Lend);break;
 case While:role[v.a]=j;open(v.a,LoopFrame);put(v.b,Unused);break;
 case For:role[v.b]=j;put(v.c,Unused);break;
 case ForElse:role[v.a]=j;put(v.a,Unused);put(v.b,m==Unused?Unused:Soft);break;
 case Loop:open(v.b,LoopFrame);break;
 case Closure:open(v.b,BodyFrame);put(v.b,Soft);break;
 case And:case Or:role[v.a]=j;break;
 case Call:{
 int dest=callee(v);if(dest<0)break;
 Decl&f=d[dest];int q=0;
 if(int z=receiver(v)){put(z,f.moves&1?Keep:f.muts&1?Lend:ReadUse);q=1;}
 for(int z=v.a;z;z=node(z).next,q++){role[z]=-j;if(f.tag==Enum||f.moves>>q&1)put(z,f.tag==Enum?Strict:Keep);}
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
 D __noinline__ Fate fate(int j){
 Fate o{0,-1,0,false,false,false,false};
 for(int n=0;n<64;n++){
 int m=mode(j),up=role[j];if(up<0)up=-up;
 if(up&&node(up).op==Move){o.moved=true;j=up;continue;}
 if(m==Yield){o.at=j;o.viewed|=self->views>>ViewNamed&1;return o;}
 if((m==BindUse||m==Soft)&&aux(j)&&(node(aux(j)).op==Let||node(aux(j)).op==Assign)){
 o.holder=node(aux(j)).c-1;if(o.holder<0)return o;
 o.at=j;o.creator=aux(j);o.viewed|=annotated(o.holder);return o;}
 if(!up)return o;
 Node&v=node(up);int dest=callee(v);
 if(v.op==Call&&(dest<0||d[dest].tag!=Enum)){
 if((m!=ReadUse&&m!=Keep)||dest<0)return o;
 int q=receiver(v)?1:0;for(int z=v.a;z&&z!=j;z=node(z).next)q++;
 o.at=j;o.viewed|=q<d[dest].count&&(d[dest].views>>q&1);
 // A container of views keeps what it is given.
 int to=v.a;if(receiver(v))to=receiver(v);to=strip(to);
 if(m==Keep&&q&&d[dest].muts&1&&(node(to).op==Var||step(node(to).op))&&root(to)>=self->count&&annotated(root(to))){o.viewed=true;o.holder=root(to);o.creator=up;}
 return o;}
 if(m==ReadUse&&(v.op==If||v.op==Block||v.op==Match)){j=up;continue;}
 if(m!=Strict)return o;
 int ty=v.op==Set?node(node(v.a).a).ty:v.ty;
 if(types.kind(ty)==Instance)ty=types.a(ty);
 Decl*s=ty>=Named&&ty<Open?&d[ty-Named]:nullptr;
 switch(v.op){
 case Set:{
 // Only a field of a local, which cannot outlive what it shows.
 int id=root(v.a);if(node(v.a).op!=Member||id<self->count||!s||s->tag!=Struct)return o;
 int q=(node(v.a).c&~Viewed)-1;
 o.at=j;o.holder=id;o.creator=up;o.viewed|=q>=0&&(s->views>>q&1);return o;}
 case Build:{
 int z=v.a;while(z&&node(z).a!=j)z=node(z).next;
 if(s&&z)for(int q=0;q<s->count;q++)if(same(node(z).pos,s->fields[q]))o.viewed|=s->views>>q&1;
 break;}
 case Call:o.viewed|=d[dest].views!=0;break;
 case Variant:if(s)o.viewed|=s->views!=0;else o.mixed|=types.kind(ty)!=OptionOf;break;
 case Tuple:o.mixed=true;break;
 case If:case Match:case Default:o.joint=true;break;
 case Vector:case Block:case Typed:break;
 default:return o;}
 j=up;}
 return o;}
 // Whether a view of this local shows something that ends with the function. A local that is
 // a view, or can be copied, owns nothing. An array does: it lies in the frame.
 D bool dying(int id){return !h->scope[id]&&(id>=self->count||self->moves>>id&1)&&owning(id);}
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
 if(m==Yield){
 bool local=direct&&dying(from);
 for(int q=h->scope[from]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&dying(root(items[q].place));
 if(local)fail(14,node(j).pos);
 }else if(o.holder>=0)lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0),direct);
 put(j,ReadUse);return true;}
 // Whether a move parameter gets place j without the word `move`. The place may be the last value of a branch.
 D __noinline__ bool unmoved(int j){
 for(int n=0;n<200;n++){
 j=abs(role[j]);int op=node(j).op;
 if(!j||op==Move)return false;
 if(op==Call||op==Grow)return true;}
 return false;}
 // Pass 2, for a place whose value is taken over by something else.
 D void take(int j,int m){
 int ty=node(j).ty,x=node(j).pos;Place p=place(j);
 bool view=node(j).op==Range||node(j).c&Viewed&&node(j).op!=Call||(m==Yield&&self->views>>ViewResult);
 if(view||types.isSlice(ty)){
 // A view may be returned when everything it shows belongs to the caller.
 bool local=view&&dying(p.root);
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&dying(root(items[q].place));
 if(m==Yield?local:view)fail(14,x);
 return;}
 bool shows=false;for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)shows|=items[q].flags&HardView;
 bool carries=shows&&m!=Yield&&carrier(ty);
 Fate o{0,-1,0,false,false,false,false};if(carries){o=fate(j);carries=o.at!=0;}
 bool leaves=m==Yield||(carries&&mode(o.at)==Yield);
 if(carries&&o.holder>=0)lend(o.holder,j,o.creator,HardView|(o.joint?Joint:0),false);
 if(leaves&&shows)for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)if(items[q].flags&HardView&&dying(root(items[q].place))){fail(14,x);return;}
 if(m!=Force&&(copies(ty)||((m==Soft||m==Yield)&&plain(ty))))return;
 if(p.index&&m==Strict&&plain(ty))return;
 if(p.index){fail(14,x);return;}
 if(p.n)for(int q=node(j).a;q&&(step(node(q).op)||node(q).op==Var);q=node(q).a)if(linear(node(q).ty)){fail(14,x);return;}
 int ref=h->locals[p.root].ref;
 if(ref==EachFresh){fail(14,x);return;}
 if(readOnly(p.root)||(ref==Each&&m==Keep&&unmoved(j))){fail(12,x);return;}
 if(m==Yield&&p.root<self->count&&self->muts>>p.root&1){fail(14,x);return;}
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next){
 Item&i=items[q];int from=root(i.place);
 if(i.flags&HardView&&carries)continue;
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
 D void bindPattern(int j,int id){
 int about=aux(j),at=about,creator=j;
 if(node(at).op==LetPat||node(at).op==ForIn){creator=node(at).op==LetPat?at:node(at).b;at=node(at).b;}
 int flags=node(about).op==ForIn?ElementView:0;
 bool taken=node(at).op==Move||mode(at)==Force;if(flags&&node(at).op==Mut)flags|=Lent;at=strip(at);
 while(node(at).op==Propagate||node(at).op==Default)at=strip(node(at).a);
 if(taken||root(at)<0){if(linear(h->locals[id].ty))add(Owed,j,j,0);return;}
 if((root(at)==id)||plain(h->locals[id].ty))return;
 lend(id,at,creator,flags);}
 // One argument must be the only way to reach a place that the call changes or keeps.
 D void aliases(Node v,Decl&f){
 int q=0;
 for(int z=v.a;z;z=node(z).next,q++){
 bool changes=node(z).op==Mut,keeps=f.tag==Fn&&f.moves>>q&1;
 if(!changes&&!keeps)continue;
 int at=strip(z);if(root(at)<0||(keeps&&copies(node(at).ty)))continue;
 Place p=place(at);
 for(int o=v.a;o;o=node(o).next){
 if(o==z||(!changes&&o>z))continue;
 int other=strip(o);
 if(!(node(other).op==Var||step(node(other).op))||root(other)!=p.root)continue;
 if(node(o).op!=Mut&&plain(node(other).ty)&&node(other).ty<Named)continue;
 if(overlap(p,place(other)))fail(changes?15:11,node(o).pos);}}}
 D void shown(const Node&call,int id,int creator){
 auto one=[&](int z,bool lent){
 z=strip(z);if(!z||!(node(z).op==Var||step(node(z).op))||root(z)<0||(plain(node(z).ty)&&!types.isArray(node(z).ty)))return;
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
 case Contract:case Provide:leak=ctx[v.b];break;}
 ctx[j]=leak;
 if(leak&&(v.op==Return||j==h->root)){fail(14,v.pos);return;}}}
 D void collect(){
 for(int j=0;j<h->nl;j++)h->scope[j]=0;
 for(int j=0;j<self->count;j++)if(self->moves>>j&1&&linear(self->types[j]))add(Owed,-1-j,0,0);
 for(int j=1;j<=h->nn&&!r->error;j++){
 Node v=node(j);int m=mode(j);
 if(m==Unused&&fresh(j)&&linear(v.ty))fail(17,v.pos);
 if(v.op==Set&&step(node(v.a).op))written(v.a,false);
 if(isPlace(j)){
 // `view [T]` takes a slice. An array or a Vec does not become one there.
 if(v.c&Viewed&&v.op!=Call&&fate(j).viewed)fail(4,v.pos);
 if(m==Lend&&(step(v.op)||types.isSlice(v.ty)))written(j,true); // a plain local is no slice and in none
 if(m==BindUse){
 Node to=node(aux(j));int id=to.c-1;
 if(id<0)continue;
 bool slice=types.isSlice(v.ty);
 bool view=v.op==Range||v.c&Viewed||(!slice&&k(h->locals[id].name+1)==':'&&annotated(id)&&!plain(v.ty)&&!carrier(v.ty));
 if(view||slice||!plain(v.ty))lend(id,j,aux(j),(view?HardView:0)|(v.op==Range?Ranged:0)|(step(node(to.a).op)||node(to.a).op==Var?0:Joint),view||!slice||readOnly(root(j)));}
 else if(m==Blend){
 // Only a view is taken along. An owner is copied.
 bool view=h->scope[root(j)]!=0&&!plain(v.ty);
 // What a parameter lent stays its own: the new local is one more view of it.
 bool lent=false;if(view)for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)lent|=readOnly(root(items[q].place));
 int to=lent?aux(j):0;
 if(to&&node(to).op==Let&&node(to).c)lend(node(to).c-1,j,to,HardView|Joint,false);else to=0;
 put(j,view&&!to?Soft:ReadUse);if(view&&!to)take(j,Soft);}
 else if(m==Keep&&unwritten(j))fail(12,v.pos);
 else if((m==Strict||m==Keep)&&stored(j));
 else if(m==Strict||m==Keep||m==Soft||m==Yield||m==Force)take(j,m);
 else if(m==Lend){
 for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)
 // Changing a container of views does not change what they show.
 if(readOnly(root(items[q].place))&&!(items[q].flags&HardView&&(types.kind(v.ty)==Instance||carrier(v.ty))))fail(12,v.pos);}}
 else if(v.op==Let&&v.c){
 int id=v.c-1,from=v.a;
 if(!isPlace(from)&&linear(h->locals[id].ty))add(Owed,j,j,0);
 // A returned view may show anything that was lent to the call.
 if(callee(node(from))>=0&&d[callee(node(from))].views>>ViewHeld)shown(node(from),id,j);}
 else if(m==Yield&&callee(v)>=0&&d[callee(v)].views>>ViewHeld)shown(v,-1,j);
 else if(m==Strict&&callee(v)>=0&&d[callee(v)].views>>ViewHeld&&d[callee(v)].tag!=Enum){
 Fate o=fate(j);if(o.at&&(mode(o.at)==Yield||o.holder>=0))shown(v,o.holder,mode(o.at)==Yield?j:o.creator);}
 else if(v.op==Build&&v.b&&root(v.b)>=0&&readOnly(root(v.b)))rest(v);
 else if(v.op==Move&&root(strip(j))>=0&&place(strip(j)).index)fail(14,v.pos);
 else if(v.op==ForIn){int at=strip(v.b);if(node(v.b).op!=Move&&root(at)>=0)add(LoopSource,at,v.b,HardView);}
 else if(v.op==PatBind&&m==PatUse&&v.b)bindPattern(j,v.b-1);
 else if(v.op==PatField&&m==PatUse&&!v.a&&v.b)bindPattern(j,v.b-1);
 else if(callee(v)>=0)aliases(v,d[callee(v)]);}}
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
 auto lent=[&](int at){return at<self->count&&!(self->moves>>at&1);};
 if(lent(id))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(lent(root(items[q].place)))return false;
 return true;}
 // Pass 3 follows items low..low+63, one bit each. Its records are too large for the stack, where
 // each word takes a cache line. They lie behind the operations, in space nothing uses yet.
 Entry*e;Frame*frames;int low,count,depth,top,inner; // depth: frames that fit. inner: see Frame::outer
 // near[id&63] has the items whose place or holder is that local, near[64+(at&63)] those made at that node.
 // Null when there are so few that looking at all is cheaper.
 U*near;int*order; // order: which item each bit stands for, or null when they are in order
 D U every(){return count>63?~0ull:(1ull<<count)-1;}
 D U about(int id){return near?near[id&63]:every();}
 D Item&item(int q){return items[order?order[low+q]:low+q];}
 Flow now;U needs,reads;
 U roots,holders,makers; // hashed sets. makers: calls and assignments that made an item
 U hard,joint,owed,lent,mutable_,exclusive;
 U after;           // places the ensures clauses read
 U seen;            // the lender was used after the borrow
 D __noinline__ void start(int from){
 low=from;count=min(64,n-low);top=0;inner=-1;
 char*p=(char*)(h->ir+h->no);U left=(char*)(h->ir+h->ops)-p,head=(U(count)*sizeof(Entry)+7)&~7ull;
 if(left<head){fail(8,self->name);return;}
 e=(Entry*)p;p+=head;left-=head;near=nullptr;
 if(count>8&&left>=128*sizeof(U)){near=(U*)p;p+=128*sizeof(U);left-=128*sizeof(U);for(int q=0;q<128;q++)near[q]=0;}
 frames=(Frame*)p;depth=left/sizeof(Frame);
 roots=holders=makers=exclusive=hard=joint=owed=lent=mutable_=needs=reads=after=seen=0;
 for(int q=0;q<count;q++){
 Item&i=item(q);e[q]={i.holder,i.creator,-1,0,0,false,false,where(i)};U bit=1ull<<q;
 roots|=1ull<<(e[q].place.root&63);
 if(near){near[e[q].place.root&63]|=bit;if(i.holder>=0)near[i.holder&63]|=bit;near[64+(i.creator&63)]|=bit;}
 if(int op=node(max(i.creator,0)).op;op==Call||op==Set)makers|=1ull<<(i.creator&63);
 if(i.holder>=0)holders|=1ull<<(i.holder&63);
 if(i.holder!=Moved)lent|=bit;
 if(i.holder==Owed)owed|=bit;
 if(i.flags&Joint)joint|=bit;
 if(i.flags&HardView)hard|=bit;
 if(i.flags&Lent)exclusive|=bit;
 if(e[q].place.root<self->count&&self->muts>>e[q].place.root&1)mutable_|=bit;}
 now=Flow{};now.fresh=now.bound=0;
 for(int q=0;q<count;q++)if(owed>>q&1&&item(q).place<0)now.held|=1ull<<q;}
 D void push(){if(top==depth){fail(8,self->name);return;}frames[top].kind=BranchFrame;frames[top].saved=now;frames[top].exit=Flow{};frames[top].back=Flow{};frames[top].spoils=0;top++;}
 D __noinline__ void enter(int kind,int at){push();if(r->error)return;frames[top-1].kind=kind;frames[top-1].start=at;frames[top-1].needs=needs;frames[top-1].reads=reads;frames[top-1].outer=inner;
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
 // A closure at x may not move what it captured, so there a name is never more than a copy.
 // A closure takes a captured value as a whole, so nodes from..to may not name a local that lost a part before.
 D __noinline__ void emptied(U gone,int from,int to){
 for(int j=from;j<to;j++)if(int id=node(j).op==Var?root(j):node(j).op==Assign?node(j).c-1:-1;id>=0)
 for(U w=gone&about(id);w;w&=w-1)if(e[__ffsll(w)-1].place.root==id){fail(11,node(j).pos);return;}
 if(needs&gone)fail(11,node(from).pos);}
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
 if(f.back.gone&needs&~joint)fail(11,x);else if(f.back.stale&reads)fail(13,x);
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
 now.stale|=now.held&frames[q].spoils;
 now.later&=~later;now.failing&=~onError;}
 // An error goes to the innermost catch, else out of the function. A closure ends the search.
 D __noinline__ void raises(int x){
 int q=top-1;while(q>=0&&frames[q].kind!=TryFrame&&frames[q].kind!=BodyFrame)q--;
 if(q<0)exits(x,true);else if(frames[q].kind==TryFrame){
 U later=now.later,onError=now.failing,held=now.held,stale=now.stale;unwind(q,x,true);frames[q].back.join(now);
 now.later=later;now.failing=onError;now.held=held;now.stale=stale;}}
 // Linear values bound at node `from` or later end here.
 D __noinline__ void ends(int from,int x){
 if(!(now.held&owed))return;
 for(int q=0;q<count;q++)if(now.held&owed&1ull<<q&&e[q].creator>=from)fail(17,x);}
 D __noinline__ void declare(int id,int at){
 if(!((roots|holders)>>(id&63)&1))return;
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;U bit=w&-w;
 if(e[q].place.root==id){now.gone&=~bit;now.fresh|=bit;now.out&=~bit;if(owed&bit&&e[q].creator==at){now.held|=bit;now.failing&=~bit;}}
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
 U bad=now.gone&touched;
 if(bad&~joint)fail(11,x);
 // A consumed joint view took one of its lenders. The others stay usable, but not all of them.
 if(bad&joint)for(int q=0;q<count;q++)if(bad&joint&1ull<<q){
 now.gone&=~(1ull<<q);U rest=0;
 for(int o=0;o<count;o++)if(joint>>o&1&&e[o].holder==e[q].holder)rest|=1ull<<o;
 if(!(now.gone&rest))fail(14,x);}
 needs|=touched&~now.fresh;
 if(write&&!p.n){now.stale&=~mine;now.named&=~mine;now.bound|=mine;now.held&=~mine;now.used&=~mine;}
 else{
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
 // The names of a pattern are borrowed when its subject is read.
 if(m==Peek)for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;item(q).place==j&&e[q].holder>=0&&node(e[q].creator).op>=PatBind&&node(e[q].creator).op<=PatField)now.out|=1ull<<q;
 int ty=node(j).ty;
 bool takes=m==Force||(m==Strict&&!copies(ty)&&!(plain(ty)&&p.index))||(m==Keep&&!copies(ty))||((m==Soft||(m==Yield&&!(self->views>>ViewResult)))&&!plain(ty)&&!copies(ty));
 if((m==BindUse||m==Peek)&&!p.index&&node(j).op!=Range&&!plain(ty)&&over&now.held&&owned(id))names(p,over&now.held,x);
 if(!takes&&m!=Lend)return;
 now.stale|=over&now.held;
 if(node(j).op==Range)return;
 claim(mine,m==Lend,x);
 if(!takes)return;
 now.gone|=same&~lent;
 if(owed&now.held)for(int q=0;q<count;q++)if(owed>>q&1){
 // Consuming a view of a linear value consumes that value.
 bool his=e[q].place.root==id;
 for(int z=h->scope[id]-1;z>=0&&!his;z=items[z].next)his=root(items[z].place)==e[q].place.root;
 if(his)now.held&=~(1ull<<q);}}
 // The items that deferred action v spoils when it runs, held or not. views: those it reads through.
 U views;
 D __noinline__ U spoils(int v){
 U all=0;views=0;
 for(int j=first(v);j<=v;j++){
 int id=-1,m=mode(j);Place p;
 if(isPlace(j)){
 id=root(j);p=place(j);
 if(m!=SubUse||p.n)for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].holder==id)views|=w&-w;
 if(m!=Lend&&m!=SubUse&&m!=Force&&((m!=Strict&&m!=Keep)||copies(node(j).ty)))continue;
 }else if(node(j).op==Assign){id=node(j).c-1;p=Place{id,0,{},false};}
 if(id<0)continue;
 if(inner>=0)changes(id);
 for(U w=about(id);w;w&=w-1)if(int q=__ffsll(w)-1;e[q].place.root==id&&(covers(p,e[q].place)||covers(e[q].place,p)))all|=w&-w;}
 return all;}
 D __noinline__ void defers(const Node&v){
 U all=spoils(v.a);
 for(int q=top-1;q>=0;q--){if(!v.b||frames[q].kind==TryFrame)frames[q].spoils|=all;if(q==inner)break;}}
 // Block v ends and its deferred actions run, the last one first. Each kept what it uses in its own node.
 D __noinline__ void settle(const Node&v){
 U read=0,spoilt=0;
 for(int z=v.a;z;z=node(z).next)if(node(z).op==Defer){
 U uses=(U)(unsigned)node(z).ty<<32|(unsigned)node(z).c;
 if(now.gone&uses&~owed&~now.failing)fail(11,node(z).pos);
 if(!node(z).b)needs|=uses&~now.fresh;
 now.later&=~uses;now.failing&=~uses;
 if(node(z).b)continue;
 rereads(now.named&uses);
 U all=spoils(node(z).a)&now.held;
 if(all&read||now.stale&views)fail(13,node(z).pos);
 suspects(now.named&views,node(z).pos);
 read|=views;spoilt|=all;}
 now.stale|=spoilt;}
 int failed; // the first error of the groups walked so far. A local here costs the kernel a register
 int from,to;bool inside; // the nodes to walk. inside: they lie in a loop, a closure or a deferred action
 D void flow(int group){
 start(group);
 if(inside&&!r->error)enter(BodyFrame,from);
 for(int j=from;j<=to&&!r->error;j++){
 for(int q=ctx[j]>>4&255;q&&!r->error;q>>=2)enter(q&3,j);
 if(r->error)return;
 Node&v=node(j);
 switch(v.op){
 case Var:case Member:case Index:case Range:if(isPlace(j))access(j,mode(j));break;
 case Part:for(int q=v.c;q;q=int(h->ir[q-1].val))partUse(h->ir[q-1].a,v.pos);break; // see Lower::part
 case Let:if(v.c)declare(v.c-1,j);break;
 case PatBind:case PatField:if(v.b&&mode(j)==PatUse){int op=node(aux(j)).op;declare(v.b-1,j);(void)op;}break;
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
 int q=top-1;while(q>=0&&frames[q].kind!=BodyFrame)q--;
 if(q<0)exits(v.pos,false);else{unwind(q,v.pos,false);frames[q].exit.join(now);}
 dies();break;}
 case Propagate:raises(v.pos);break;
 case Call:if(makers>>(j&63)&1)created(j);break;
 case Break:if(inner>=0){ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner&&frames[inner-1].kind==ElseFrame?inner-1:inner].exit.join(now);}dies();break;
 case Continue:if(inner>=0){ends(frames[inner].start,v.pos);unwind(inner,v.pos,false);frames[inner].back.join(now);}dies();break;
 case If:case ForElse:frames[top-1].exit.join(now);now=frames[--top].exit;break;
 case And:case Or:case Default:now.join(frames[--top].saved);break;
 case Arm:ends(first(v.b),v.pos);frames[top-1].exit.join(now);now=frames[top-1].saved;break;
 case Match:now=frames[--top].exit;break;
 case Try:if(v.c)now=frames[--top].exit;break;
 case Fail:raises(v.pos);dies();break;
 case Block:
 if(j!=(node(h->root).op==Contract?node(h->root).b:h->root))ends(first(j),v.pos);
 settle(v);break;
 case ForIn:
 for(int q=0;q<count;q++)if(e[q].creator==v.b&&e[q].holder==LoopSource){
 Frame&f=frames[top-1];U bit=1ull<<q;
 if(top>1&&frames[top-2].kind==ElseFrame){Flow&o=frames[top-2].exit;if(o.stale&bit)fail(13,v.pos);o.held&=~bit;}
 if((now.stale|f.back.stale|f.exit.stale)&bit)fail(13,v.pos);
 f.exit.held&=~bit;f.back.held&=~bit;now.held&=~bit;}
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case Loop:
 // Every way back gives the values of the loop anew.
 for(int z=v.a;z;z=node(z).next)for(U w=about(node(z).c-1);w;w&=w-1){
 int q=__ffsll(w)-1;
 if(e[q].place.root==node(z).c-1)frames[top-1].back.gone&=~(1ull<<q);
 if(e[q].holder==node(z).c-1)frames[top-1].back.stale&=~(1ull<<q);}
 [[fallthrough]];
 case While:case For:inner=frames[top-1].outer;leave(v.pos,true);break;
 case Closure:
 if(U gone=frames[top-1].saved.gone&~joint)emptied(gone,frames[top-1].start,j);
 // A capture may not be moved out. A parameter may, when it says so, and a local of the closure.
 if(U out=now.gone&~frames[top-1].saved.gone&~now.fresh&~joint)for(int q=0;q<count;q++)if(out>>q&1){
 int z=v.a;while(z&&node(z).pos!=h->locals[e[q].place.root].name)z=node(z).next;
 if(z?node(z).b!=2:h->locals[e[q].place.root].name<v.pos)fail(!z?14:node(z).b?16:12,v.pos);}
 // What it changes stays changed for the views made outside.
 {Flow&o=frames[top-1].exit;U spoilt=(now.stale&~now.bound)|(o.stale&~o.bound)|(frames[top-1].back.stale&frames[top-1].saved.held);
 inner=frames[top-1].outer;leave(v.pos,false);now.stale|=spoilt;}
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
 case If:if(j==up.a)push();else{frames[top-1].exit=now;now=frames[top-1].saved;}break;
 case Match:case And:case Or:case Default:case LetPat:push();break;
 case Try:if(up.c){
 // From here on the frame is that of the arms: caught states enter, all results leave.
 Frame&f=frames[top-1];Flow&caught=f.back;
 if(node(j).op==Call||node(j).op==CallOf)caught.join(now);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;caught.fresh|=f.saved.fresh;caught.bound|=f.saved.bound;
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 f.kind=BranchFrame;f.exit=now;f.saved=now=caught;}break;
 case While:frames[top-1].exit.join(now);break;
 case For:case ForIn:
 if(role[p]>0&&node(role[p]).op==ForElse){push();if(!r->error)frames[top-1].kind=ElseFrame;}
 enter(LoopFrame,j+1);if(up.op==ForIn&&!r->error){
 created(j);
 for(int q=first(up.a);q<=up.a;q++)if((node(q).op==PatBind||node(q).op==PatField)&&node(q).b)declare(node(q).b-1,q);}
 if(!r->error)frames[top-1].exit.join(now);break;}}}
 if(to==h->nn)exits(self->name,false);
 reported();
 }
 // What only the end of the walk decides. It may have stopped at an error that comes later in the source.
 D __noinline__ void reported(){
 if(r->error==8)return;
 int code=0,x=0;
 for(int q=0;q<count;q++){
 if(seen>>q&1&&e[q].took>=0&&(!code||e[q].took<x)){code=14;x=e[q].took;}
 if(e[q].suspect&&(!code||e[q].suspect<x)){code=13;x=e[q].suspect;}}
 if(code){r->error=0;fail(code,x);}}
 D __noinline__ void created(int at){
 for(U w=near?near[64+(at&63)]:every();w;w&=w-1)if(int q=__ffsll(w)-1;e[q].creator==at){
 U bit=1ull<<q;now.stale&=~bit;now.named&=~bit;now.bound|=bit;now.held|=bit;now.out|=bit;now.used=(now.used&~bit)|(hard&bit);}}
 D __noinline__ void partUse(int id,int x){
 for(U w=about(id);w;w&=w-1){
 int q=__ffsll(w)-1;
 if(e[q].place.root==id){if(now.gone>>q&1)fail(11,x);needs|=w&-w&~now.fresh;}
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
KERNEL void own(Job g,int part){
 INDEX+g.base;if(!g.mine(i,part))return;
 Report localReport;if(!g.worker(localReport,true,Owning))return;
 Decl&d=g.d[i];if(!d.code())return;
 if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}
 Function*h=g.f+i;bool impl=d.owner>=0&&d.tag==Fn;
 if(!h->owns&&!impl)return;
 // pc is free until generate writes it.
 int nodes=h->nn+1,known=answersRoom(nodes),spare=h->ops+1-2*nodes-known;
 if(spare<0){g.fail(8,d.name);return;}
 Owner o{g,h,&d,h->pc,h->pc+nodes,(Item*)(h->pc+2*nodes+known),0,spare/5,d.copied|(d.owner>=0?g.d[d.owner].copied:0),0,nullptr};
 for(int q=0;q<known;q++)h->pc[2*nodes+q]=0;
 if(impl)o.implResult();
 if(!h->owns||g.r->error)return;
 if(int kept=(h->nl+4)/5;kept<o.room){o.room-=kept;o.until=(int*)(o.items+o.room);}
 o.usage();o.collect();
 o.order=nullptr;bool many=o.n>64&&!g.r->error&&o.plan();
 if(g.r->error)return;
 // Every group is walked, so that the first error does not depend on what shares a group.
 o.failed=0;
 for(int base=0;base<o.n&&o.failed!=8;base+=64){
 o.from=1;o.to=h->nn;o.inside=false;if(many)o.window(base);
 o.flow(base);
 if(g.r->error){o.failed=g.r->error;g.r->error=0;}}
 g.r->error=o.failed;}
