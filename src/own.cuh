#pragma once
// Ownership: moves, views and exclusive access, one worker per function.
//
// Nodes are created in evaluation order, so a scan over the node array visits a
// program point after everything evaluated before it. Three linear passes:
//  1. backward: every parent tells its children how their value is used.
//  2. forward: collects items and rejects what needs no control flow.
//  3. forward: a may-analysis over the items, 64 at a time, one bit each. Loops
//     need no iteration: a loop remembers which items its body uses before
//     killing them, and compares that with what reaches the back edge.
//
// An item is a moved place, or a pair (holder, lender) made by `let q = p`.
// Such a q only borrows until it is itself consumed, which then moves p.
// Strict: stored in a value. Keep: passed to a move parameter. Soft: assigned to a
// local. Yield: returned. Blend: one branch of a value whose other branch is fresh.
enum Usage{ReadUse,SubUse,FieldUse,Strict,Keep,Soft,Yield,BindUse,Force,Lend,PatUse,Blend,Peek,Unused};
// Joint: the holder views one of several places, whichever branch ran.
enum {HardView=1,ElementView=2,Joint=4};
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
 U out=0,gone=0,stale=0,held=0,used=0,fresh=~0ull,bound=~0ull,later=0,failing=0;
 D void join(const Flow&o){out|=o.out;gone|=o.gone;stale|=o.stale;held|=o.held;used|=o.used;fresh&=o.fresh;bound&=o.bound;later|=o.later;failing|=o.failing;}
};
struct Frame{Flow saved,exit,back;U needs,reads;int kind,start,outer;}; // outer: the loop, defer or closure around it, or -1
struct Entry{int holder,creator;Place place;};
struct Owner:Job{
 Function*h;Decl*self;int*ctx,*role;Item*items;int n,room;
 unsigned copied; // bit i: type parameter i is Copy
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
 // Plain values hold no owner: a value of this type may be duplicated bit by bit.
 D __noinline__ bool plain(int ty,int level=0){
 ty=base(ty);
 if(ty<Composite){
 if(param(ty))return copied>>(ty-Param)&1;
 if(ty<Named)return ty!=Str;
 if(level>6)return false;
 Decl&v=d[ty-Named];if(v.flags&Copied)return true;if(v.flags&Linear)return false;
 int count=v.tag==Struct?v.count:v.arity,*parts=v.tag==Struct?v.types:v.params;
 for(int q=0;q<count;q++)if(!plain(parts[q],level+1))return false;
 return true;}
 int kind=types.kind(ty);
 if(kind==ArrayOf||kind==OptionOf)return plain(types.a(ty),level+1);
 if(kind==TupleOf){for(int q=types.a(ty);q;q=types.b(q))if(!plain(types.a(q),level+1))return false;return true;}
 if(kind==ResultOf)return plain(types.a(ty),level+1)&&plain(types.b(ty),level+1);
 return kind==FnOf;}
 // Passing one of these to a move parameter leaves the original usable.
 D bool copies(int ty){
 ty=base(ty);
 if(ty<Named)return plain(ty);
 if(ty<Composite)return d[ty-Named].flags&Copied;
 int kind=types.kind(ty);
 return kind==SliceOf||kind==FnOf||(kind==ArrayOf&&plain(ty));}
 D __noinline__ bool linear(int ty,int level=0){
 int kind=types.kind(ty);
 if(kind==OptionOf||kind==ArrayOf)return level<8&&linear(types.a(ty),level+1);
 if(kind==TupleOf&&level<8)for(int q=types.a(ty);q;q=types.b(q))if(linear(types.a(q),level+1))return true;
 if(kind==Instance)ty=types.a(ty);
 return ty>=Named&&ty<Composite&&d[ty-Named].flags&Linear;}
 D Place where(const Item&i){
 if(i.holder!=Owed)return place(i.place);
 int id=-1-i.place;if(id<0)id=node(i.place).op==Let?node(i.place).c-1:node(i.place).b-1;
 return {id,0,{},false};}
 D bool readOnly(int id){return id<self->count&&!((self->muts|self->moves)>>id&1);}
 D void add(int holder,int at,int creator,int flags){
 if(n>=room){fail(8,self->name);return;}
 items[n]={holder,at,creator,flags,-1};
 if(holder>=0){items[n].next=h->scope[holder]-1;h->scope[holder]=n+1;}
 n++;}
 // holder now views the place at, and everything that place itself views.
 D void lend(int holder,int at,int creator,int flags,bool direct=true){
 int from=root(at);if(from<0||from==holder)return;
 if(direct)add(holder,at,creator,flags);
 for(int q=h->scope[from]-1;q>=0&&!r->error;q=items[q].next)add(holder,items[q].place,creator,items[q].flags|(flags&(ElementView|Joint)));}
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
 return op==Move||op==Call||op==CallOf||op==Build||op==Tuple||op==Vector||op==Variant||(op==Propagate&&root(strip(node(j).a))<0);}
 // Pass 1.
 D void usage(){
 for(int j=0;j<=h->nn;j++)ctx[j]=role[j]=0;
 put(h->root,Yield);
 for(int j=h->nn;j>0;j--){
 node(j).ty=base(node(j).ty);Node v=node(j);int m=mode(j),about=aux(j);
 if((v.op==If||v.op==Match)&&(m==BindUse||m==Yield)&&leaves(j)==3)m=Blend;
 switch(v.op){
 case Block:for(int z=v.a;z;z=node(z).next)put(z,node(z).next?Unused:m,about);break;
 case If:role[v.a]=role[v.b]=j;put(v.b,m,about);put(v.c,m,about);break;
 case Match:
 // A tuple written as the subject is matched part by part, unless an arm names all of it.
 role[v.a]=j;if(node(v.a).op==Tuple){
 bool whole=false;for(int z=v.b;z;z=node(z).next)whole|=node(node(z).b).op==PatBind;
 put(v.a,whole?Strict:SubUse);}else put(v.a,Peek);
 for(int z=v.b;z;z=node(z).next){put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Is:put(v.a,Peek);put(v.b,PatUse,v.a);break;
 case LetPat:put(v.a,PatUse,j);put(v.b,node(v.a).op==PatWild?Unused:linear(node(v.b).ty)?Force:Peek);if(v.c)role[v.b]=j;break;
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
 put(v.b,Strict);break;
 case Return:put(v.a,Yield);break;
 case Break:put(v.a,Soft);break;
 case Continue:for(int z=v.a;z;z=node(z).next)put(z,Soft);break;
 case Provide:put(v.b,m,about);break;
 case Typed:put(v.a,m,about);break;
 case Default:role[v.a]=j;put(v.b,m,about);put(v.a,m==Blend||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Propagate:put(v.a,m==Blend||m==ReadUse||m==Unused?(int)Peek:m,about);break;
 case Try:
 role[v.a]=j;if(v.c)open(v.a,TryFrame);put(v.a,m,about);
 for(int z=v.b;z;z=node(z).next){put(node(z).a,m,about);put(node(z).b,PatUse,v.a);}
 break;
 case Fail:case Repeat:put(v.a,Strict);break;
 case Defer:open(v.a,BodyFrame);break;
 case Contract:put(v.b,Yield);break;
 case Rule:if(v.b)open(v.b,BodyFrame);break;
 case Build:for(int z=v.a;z;z=node(z).next){put(z,FieldUse);put(node(z).a,Strict);}break;
 case Variant:if(v.b==2){for(int z=v.a;z;z=node(z).next){put(z,FieldUse);put(node(z).a,Strict);}break;}
 case Vector:case Tuple:for(int z=v.a;z;z=node(z).next)put(z,m!=SubUse||(node(z).op==Tuple&&mode(z)==Strict)?Strict:node(z).op==Tuple?SubUse:Peek);break;
 case Move:put(v.a,m==Strict||m==Keep?m:Force);break;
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
 for(int z=v.a;z;z=node(z).next,q++)if(f.tag==Enum||f.moves>>q&1)put(z,f.tag==Enum?Strict:Keep);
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
 // Pass 2, for a place whose value is taken over by something else.
 D void take(int j,int m){
 int ty=node(j).ty,x=node(j).pos;Place p=place(j);
 bool view=node(j).op==Range||node(j).c&Viewed&&node(j).op!=Call||(m==Yield&&self->views>>31);
 if(view||types.isSlice(ty)){
 // A view may be returned when everything it shows belongs to the caller.
 bool local=view&&!h->scope[p.root]&&(p.root>=self->count||self->moves>>p.root&1);
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next)local|=items[q].flags&HardView&&root(items[q].place)>=self->count&&!h->scope[root(items[q].place)];
 if(m==Yield?local:view)fail(14,x);
 return;}
 if(m==Force?false:m==Strict||m==Keep?copies(ty):plain(ty))return;
 if(p.index&&m==Strict&&plain(ty))return;
 if(p.index){fail(14,x);return;}
 if(p.n)for(int q=node(j).a;q&&(step(node(q).op)||node(q).op==Var);q=node(q).a)if(linear(node(q).ty)){fail(14,x);return;}
 if(readOnly(p.root)){fail(12,x);return;}
 if(m==Yield&&p.root<self->count&&self->muts>>p.root&1){fail(14,x);return;}
 for(int q=h->scope[p.root]-1;q>=0;q=items[q].next){
 Item&i=items[q];int from=root(i.place);
 if(i.flags&HardView){if(m!=Yield||(from>=self->count&&!h->scope[from]))fail(14,x);}
 else if(readOnly(from))fail(12,x);
 else if(from<self->count&&self->muts>>from&1)fail(14,x);
 else if(i.flags&ElementView||place(i.place).index)fail(14,x);}
 // The same place is usually moved in sibling branches.
 for(int q=n-1;q>=0&&q>=n-8;q--)if(items[q].holder==Moved){
 Place o=place(items[q].place);if(o.root==p.root&&o.n==p.n&&covers(o,p))return;}
 add(Moved,j,0,0);}
 D void bindPattern(int j,int id){
 int about=aux(j),at=about,creator=j;
 if(node(at).op==LetPat||node(at).op==ForIn){creator=node(at).op==LetPat?at:node(at).b;at=node(at).b;}
 int flags=node(about).op==ForIn?ElementView:0;
 bool taken=node(at).op==Move||mode(at)==Force;at=strip(at);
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
 auto one=[&](int z){
 z=strip(z);if(!z||!(node(z).op==Var||step(node(z).op))||root(z)<0||(plain(node(z).ty)&&node(z).ty<Named))return;
 if(id>=0)lend(id,z,creator,HardView);
 else{int from=root(z);if(!h->scope[from]&&(from>=self->count||self->moves>>from&1))fail(14,call.pos);}};
 one(receiver(call));for(int z=call.a;z;z=node(z).next)one(z);}
 // `..base` moves the fields that are not listed.
 D void rest(const Node&v){
 int ty=node(v.b).ty;if(types.kind(ty)==Instance)ty=types.a(ty);
 if(ty<Named||ty>=Composite)return;
 Decl&s=d[ty-Named];
 for(int q=0;q<s.count;q++){
 bool listed=false;for(int z=v.a;z;z=node(z).next)listed|=same(node(z).pos,s.fields[q]);
 if(!listed&&!plain(s.types[q])){fail(12,node(v.b).pos);return;}}}
 D void collect(){
 for(int j=0;j<h->nl;j++)h->scope[j]=0;
 for(int j=0;j<self->count;j++)if(self->moves>>j&1&&linear(self->types[j]))add(Owed,-1-j,0,0);
 for(int j=1;j<=h->nn&&!r->error;j++){
 Node v=node(j);int m=mode(j);
 if(m==Unused&&fresh(j)&&linear(v.ty))fail(17,v.pos);
 if(isPlace(j)){
 if(m==BindUse){
 Node to=node(aux(j));int id=to.c-1;
 if(id<0)continue;
 bool view=v.op==Range||v.c&Viewed;
 bool slice=types.isSlice(v.ty);
 if(view||slice||!plain(v.ty))lend(id,j,aux(j),(view?HardView:0)|(step(node(to.a).op)||node(to.a).op==Var?0:Joint),view||!slice);}
 else if(m==Blend){
 // Only a view is taken along. An owner is copied.
 bool view=h->scope[root(j)]!=0&&!plain(v.ty);
 put(j,view?Soft:ReadUse);if(view)take(j,Soft);}
 else if(m==Strict||m==Keep||m==Soft||m==Yield||m==Force)take(j,m);
 else if(m==Lend){
 for(int q=h->scope[root(j)]-1;q>=0;q=items[q].next)if(readOnly(root(items[q].place)))fail(12,v.pos);}}
 else if(v.op==Let&&v.c){
 int id=v.c-1,from=v.a;
 if(!isPlace(from)&&linear(h->locals[id].ty))add(Owed,j,j,0);
 // A returned view may show anything that was lent to the call.
 if(callee(node(from))>=0&&d[callee(node(from))].views>>31)shown(node(from),id,j);}
 else if(m==Yield&&callee(v)>=0&&d[callee(v)].views>>31)shown(v,-1,j);
 else if(v.op==Build&&v.b&&root(v.b)>=0&&readOnly(root(v.b)))rest(v);
 else if(v.op==Move&&root(strip(j))>=0&&place(strip(j)).index)fail(14,v.pos);
 else if(v.op==ForIn){int at=strip(v.b);if(node(v.b).op!=Move&&root(at)>=0)add(LoopSource,at,v.b,HardView);}
 else if(v.op==PatBind&&m==PatUse&&v.b)bindPattern(j,v.b-1);
 else if(v.op==PatField&&m==PatUse&&!v.a&&v.b)bindPattern(j,v.b-1);
 else if(callee(v)>=0)aliases(v,d[callee(v)]);}}
 // Whether nothing that belongs to the caller is reached through this local.
 D bool owned(int id){
 auto lent=[&](int at){return at<self->count&&!(self->moves>>at&1);};
 if(lent(id))return false;
 for(int q=h->scope[id]-1;q>=0;q=items[q].next)if(lent(root(items[q].place)))return false;
 return true;}
 // Pass 3 follows items low..low+63, one bit each. Its records are too large for the stack, where
 // each word takes a cache line. They lie behind the operations, in space nothing uses yet.
 Entry*e;Frame*frames;int low,count,depth,top,inner; // depth: frames that fit. inner: see Frame::outer
 Flow now;U needs,reads;
 U roots,holders;   // hashed sets
 U hard,joint,owed,lent,mutable_;
 U after;           // places the ensures clauses read
 U seen,taken;      // the lender was used after the borrow, and the view took the value
 int took;
 D __noinline__ void start(int from){
 low=from;count=min(64,n-low);top=took=0;inner=-1;
 char*p=(char*)(h->ir+h->no);U left=(char*)(h->ir+h->ops)-p,head=(U(count)*sizeof(Entry)+7)&~7ull;
 if(left<head){fail(8,self->name);return;}
 e=(Entry*)p;frames=(Frame*)(p+head);depth=(left-head)/sizeof(Frame);
 roots=holders=hard=joint=owed=lent=mutable_=needs=reads=after=seen=taken=0;
 for(int q=0;q<count;q++){
 Item&i=items[low+q];e[q]={i.holder,i.creator,where(i)};U bit=1ull<<q;
 roots|=1ull<<(e[q].place.root&63);
 if(i.holder>=0)holders|=1ull<<(i.holder&63);
 if(i.holder!=Moved)lent|=bit;
 if(i.holder==Owed)owed|=bit;
 if(i.flags&Joint)joint|=bit;
 if(i.flags&HardView)hard|=bit;
 if(e[q].place.root<self->count&&self->muts>>e[q].place.root&1)mutable_|=bit;}
 now=Flow{};now.fresh=now.bound=0;
 for(int q=0;q<count;q++)if(owed>>q&1&&items[low+q].place<0)now.held|=1ull<<q;}
 D void push(){if(top==depth){fail(8,self->name);return;}frames[top].kind=BranchFrame;frames[top].saved=now;frames[top].exit=Flow{};frames[top].back=Flow{};top++;}
 D __noinline__ void enter(int kind,int at){push();if(r->error)return;frames[top-1].kind=kind;frames[top-1].start=at;frames[top-1].needs=needs;frames[top-1].reads=reads;frames[top-1].outer=inner;
 if(kind!=TryFrame)inner=top-1;
 needs=reads=0;now.fresh=now.bound=0;}
 // What earlier passes of a loop did also holds at an exit from it.
 D void passed(Flow&o,Frame&f){
 o.out|=f.back.out;o.gone|=f.back.gone&~o.fresh;o.stale|=f.back.stale&~o.bound;
 o.held|=f.back.held&~o.bound;o.used|=f.back.used&~o.bound;
 o.fresh|=f.saved.fresh;o.bound|=f.saved.bound;}
 D __noinline__ void leave(int x,bool loop){
 Frame&f=frames[--top];
 if(loop){
 f.back.join(now);
 if(f.back.gone&needs&~joint)fail(11,x);else if(f.back.stale&reads)fail(13,x);
 seen|=f.back.out&needs;now=f.exit;
 if(top&&frames[top-1].kind==ElseFrame)passed(frames[top-1].exit,f);
 passed(now,f);
 }else{U seen=now.used;now=f.saved;now.used|=seen;}
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;}
 D void dies(){now=Flow{};}
 D __noinline__ void exits(int x,bool failing){
 if(now.gone&mutable_&~joint)fail(16,x);
 if(now.gone&~owed&(now.later|(failing?now.failing:after)))fail(11,x);
 if(now.held&owed&~(failing?now.failing:0))fail(17,x);}
 // An error goes to the innermost catch, else out of the function. A closure ends the search.
 D __noinline__ void raises(int x){
 int q=top-1;while(q>=0&&frames[q].kind!=TryFrame&&frames[q].kind!=BodyFrame)q--;
 if(q<0)exits(x,true);else if(frames[q].kind==TryFrame)frames[q].back.join(now);}
 // Linear values bound at node `from` or later end here.
 D __noinline__ void ends(int from,int x){
 if(!(now.held&owed))return;
 for(int q=0;q<count;q++)if(now.held&owed&1ull<<q&&e[q].creator>=from)fail(17,x);}
 D __noinline__ void declare(int id,int at){
 if(!((roots|holders)>>(id&63)&1))return;
 for(int q=0;q<count;q++){
 U bit=1ull<<q;
 if(e[q].place.root==id){now.gone&=~bit;now.fresh|=bit;now.out&=~bit;if(owed&bit&&e[q].creator==at){now.held|=bit;now.failing&=~bit;}}
 if(e[q].holder==id&&e[q].creator==at){
 now.stale&=~bit;now.bound|=bit;now.held|=bit;now.out|=bit;now.used=hard&bit?now.used|bit:now.used&~bit;}}}
 D __noinline__ void access(int j,int m){
 int id=root(j),x=node(j).pos;
 if(!((roots|holders)>>(id&63)&1))return;
 Place p=place(j);U over=0,same=0,above=0,below=0,mine=0;
 for(int q=0;q<count;q++){
 U bit=1ull<<q;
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
 if(write&&!p.n){now.stale&=~mine;now.bound|=mine;now.held&=~mine;now.used&=~mine;}
 else{
 if(now.stale&mine)fail(13,x);
 reads|=mine&~now.bound;}
 if(write&&p.index){now.stale|=now.held&over;return;} // some element, so nothing is known to be replaced
 if(write){
 now.stale|=now.held&(above|(below&now.used));
 now.gone&=~below;now.fresh|=below;now.held&=~below;now.used&=~below;now.out&=~below;
 return;}
 now.used|=touched&now.held;seen|=touched&now.out;
 // The names of a pattern are borrowed when its subject is read.
 if(m==Peek)for(int q=0;q<count;q++)if(items[low+q].place==j&&e[q].holder>=0&&node(e[q].creator).op>=PatBind&&node(e[q].creator).op<=PatField)now.out|=1ull<<q;
 int ty=node(j).ty;
 bool takes=m==Force||(m==Strict&&!copies(ty)&&!(plain(ty)&&p.index))||(m==Keep&&!copies(ty))||((m==Soft||m==Yield)&&!plain(ty)&&!types.isSlice(ty));
 // Naming or opening an owned value again ends the views of it. Upstream does not follow this into loops and defers.
 if((m==BindUse||m==Peek)&&inner<0&&!p.index&&node(j).op!=Range&&!plain(ty)&&over&now.held&&owned(id))now.stale|=over&now.held;
 if(!takes&&m!=Lend)return;
 now.stale|=over&now.held;
 if(node(j).op==Range)return;
 U group=mine&now.held&joint;
 if(group&&!(group&~now.used))fail(14,x);
 now.gone|=group&~now.used;
 U through=mine&now.held&~hard&~joint;
 if(through&now.used)fail(14,x);
 now.gone|=through;if(through){taken|=through;took=x;}
 if(!takes)return;
 now.gone|=same&~lent;
 if(owed&now.held)for(int q=0;q<count;q++)if(owed>>q&1){
 // Consuming a view of a linear value consumes that value.
 bool his=e[q].place.root==id;
 for(int z=h->scope[id]-1;z>=0&&!his;z=items[z].next)his=root(items[z].place)==e[q].place.root;
 if(his)now.held&=~(1ull<<q);}}
 D void flow(int from){
 start(from);
 for(int j=1;j<=h->nn&&!r->error;j++){
 for(int q=ctx[j]>>4&255;q&&!r->error;q>>=2)enter(q&3,j);
 if(r->error)return;
 Node&v=node(j);
 switch(v.op){
 case Var:case Member:case Index:case Range:if(isPlace(j))access(j,mode(j));break;
 case Part:for(int q:{v.a,v.b,v.c})if(q){Place p{q-1,0,{},false};partUse(p.root,v.pos);}break;
 case Let:if(v.c)declare(v.c-1,j);break;
 case PatBind:case PatField:if(v.b&&mode(j)==PatUse){int op=node(aux(j)).op;declare(v.b-1,j);(void)op;}break;
 case LetPat:
 if(v.c)now=frames[--top].saved;
 created(j);break;
 case Assign:{
 // The target is a whole local, so build its place by hand.
 int id=v.c-1;if(id<0||!((roots|holders)>>(id&63)&1))break;
 for(int q=0;q<count;q++){
 U bit=1ull<<q;
 if(owed&bit){if(e[q].place.root==id){if(now.held&bit)fail(17,v.pos);now.held|=bit;}continue;}
 if(e[q].place.root==id){
 if(now.held&now.used&bit)now.stale|=bit;
 now.gone&=~bit;now.fresh|=bit;now.held&=~bit;now.used&=~bit;now.out&=~bit;}
 if(e[q].holder==id){
 now.stale&=~bit;now.bound|=bit;
 if(e[q].creator==j){now.held|=bit;now.out|=bit;now.used|=hard&bit;}
 else{now.held&=~bit;now.used&=~bit;}}}
 break;}
 case Set:access(v.a,SubUse);break;
 case Return:{
 int q=top-1;while(q>=0&&frames[q].kind!=BodyFrame)q--;
 if(q<0)exits(v.pos,false);
 dies();break;}
 case Propagate:raises(v.pos);break;
 case Break:if(inner>=0){ends(frames[inner].start,v.pos);frames[inner&&frames[inner-1].kind==ElseFrame?inner-1:inner].exit.join(now);}dies();break;
 case Continue:if(inner>=0)ends(frames[inner].start,v.pos);if(inner>=0)frames[inner].back.join(now);dies();break;
 case If:case ForElse:frames[top-1].exit.join(now);now=frames[--top].exit;break;
 case And:case Or:case Default:now.join(frames[--top].saved);break;
 case Arm:ends(first(v.b),v.pos);frames[top-1].exit.join(now);now=frames[top-1].saved;break;
 case Match:now=frames[--top].exit;break;
 case Try:if(v.c)now=frames[--top].exit;break;
 case Fail:raises(v.pos);dies();break;
 case Block:
 if(j!=(node(h->root).op==Contract?node(h->root).b:h->root))ends(first(j),v.pos);
 // Deferred actions run now. Each one kept what it uses in its own node.
 for(int z=v.a;z;z=node(z).next)if(node(z).op==Defer){
 U uses=(U)(unsigned)node(z).ty<<32|(unsigned)node(z).c;
 if(now.gone&uses&~owed&~now.failing)fail(11,node(z).pos);
 now.later&=~uses;now.failing&=~uses;}
 break;
 case ForIn:
 for(int q=0;q<count;q++)if(e[q].creator==v.b&&e[q].holder==LoopSource){
 Frame&f=frames[top-1];U bit=1ull<<q;
 if(top>1&&frames[top-2].kind==ElseFrame){Flow&o=frames[top-2].exit;if(o.stale&bit)fail(13,v.pos);o.held&=~bit;}
 if((now.stale|f.back.stale|f.exit.stale)&bit)fail(13,v.pos);
 f.exit.held&=~bit;f.back.held&=~bit;now.held&=~bit;}
 inner=frames[top-1].outer;leave(v.pos,true);break;
 case While:case For:case Loop:inner=frames[top-1].outer;leave(v.pos,true);break;
 case Closure:
 if(now.gone&~frames[top-1].saved.gone&~now.fresh&~joint)fail(14,v.pos); // a capture may not be moved out
 inner=frames[top-1].outer;leave(v.pos,false);break;
 case Rule:if(v.b){
 // Checked at every normal exit, on what is left then.
 U uses=needs&~owed;inner=frames[top-1].outer;leave(v.pos,false);after|=uses;}break;
 case Defer:{
 // The action runs at the end of the block: remember its uses, and undo its moves.
 U uses=needs&~owed,spent=frames[top-1].saved.held&~now.held&owed;
 inner=frames[top-1].outer;leave(v.pos,false);
 if(v.b)now.failing|=uses|spent;else{now.later|=uses;now.held&=~spent;}
 node(j).c=(int)uses;node(j).ty=(int)(uses>>32);break;}}
 if(int p=role[j]){
 Node&up=node(p);
 switch(up.op){
 case If:if(j==up.a)push();else{frames[top-1].exit=now;now=frames[top-1].saved;}break;
 case Match:case And:case Or:case Default:case LetPat:push();break;
 case Try:if(up.c){
 // From here on the frame is that of the arms: caught states enter, all results leave.
 Frame&f=frames[top-1];Flow caught=f.back;
 if(node(j).op==Call||node(j).op==CallOf)caught.join(now);
 now.fresh|=f.saved.fresh;now.bound|=f.saved.bound;caught.fresh|=f.saved.fresh;caught.bound|=f.saved.bound;
 needs=f.needs|(needs&~f.saved.fresh);reads=f.reads|(reads&~f.saved.bound);
 f.kind=BranchFrame;f.exit=now;f.saved=now=caught;}break;
 case While:frames[top-1].exit.join(now);break;
 case For:case ForIn:
 if(role[p]&&node(role[p]).op==ForElse){push();if(!r->error)frames[top-1].kind=ElseFrame;}
 enter(LoopFrame,j+1);if(up.op==ForIn&&!r->error){
 created(j);
 for(int q=first(up.a);q<=up.a;q++)if((node(q).op==PatBind||node(q).op==PatField)&&node(q).b)declare(node(q).b-1,q);}
 if(!r->error)frames[top-1].exit.join(now);break;}}}
 exits(self->name,false);
 if(taken&seen)fail(14,took);
 }
 D __noinline__ void created(int at){
 for(int q=0;q<count;q++)if(e[q].creator==at){
 U bit=1ull<<q;now.stale&=~bit;now.bound|=bit;now.held|=bit;now.out|=bit;now.used=(now.used&~bit)|(hard&bit);}}
 D __noinline__ void partUse(int id,int x){
 for(int q=0;q<count;q++){
 if(e[q].place.root==id&&now.gone>>q&1)fail(11,x);
 if(e[q].holder==id&&now.stale>>q&1)fail(13,x);}}
};
KERNEL void own(Job g,int part){
 INDEX+g.base;if(!g.mine(i,part))return;
 Report localReport;if(!g.worker(localReport,true,Owning))return;
 Decl&d=g.d[i];if(!d.code())return;
 if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}
 Function*h=g.f+i;if(!h->owns)return;
 // pc is free until generate writes it.
 int nodes=h->nn+1,spare=h->ops+1-2*nodes;
 if(spare<0){g.fail(8,d.name);return;}
 Owner o{g,h,&d,h->pc,h->pc+nodes,(Item*)(h->pc+2*nodes),0,spare/5,d.copied|(d.owner>=0?g.d[d.owner].copied:0)};
 o.usage();o.collect();
 for(int base=0;base<o.n&&!g.r->error;base+=64)o.flow(base);}
