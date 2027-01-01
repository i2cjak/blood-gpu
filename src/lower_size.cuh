#pragma once
// Blood source layout is independent of the backend's word-strided storage.
// Pack the byte size above the low byte containing the alignment, at most 128.
// A hidden layout word holds the alignment less one instead, so that the
// largest of several alignments is the OR of their low bytes.
enum {LayoutBoth,LayoutSize,LayoutAlign,LayoutTypeIdLo,LayoutTypeIdHi};
D U mixTypeId(U h,U v,U k){
 h=(h^v)*k;h^=h>>32;
 h=(h^v)*k;h^=h>>32;
 return h;}
// Deterministic structural nominal type-id hash (never uses interned Composite IDs, never 0).
// lo and hi use independent seeds and odd multipliers; generic parameters carry both words.
D __noinline__ void emitTypeId(Lower&l,int ty,int x,int mode){
 if(param(ty)){
 unsigned bit=1u<<(ty-Param);
 bool impl=l.self->owner>=0&&l.d[l.self->owner].tag==Impl;
 unsigned mask=impl?l.d[l.self->owner].typeIds:l.self->typeIds;
 if(!(mask&bit)){l.fail(5,x);return;}
 if(impl){
 Decl&o=l.d[l.self->owner];
 int base=o.bounds+__popc(o.layouts)+2*__popc(mask&(bit-1));
 if(mode!=1){l.emit(Load,l.reach(l.self->inputs()-1));l.emit(Field,l.d[l.self->home].ops);l.emit(Field,base);}
 if(mode!=0){l.emit(Load,l.reach(l.self->inputs()-1));l.emit(Field,l.d[l.self->home].ops);l.emit(Field,base+1);}}
 else{
 int slot=l.self->count+l.self->bounds+l.self->needs+__popc(l.self->layouts)+2*__popc(mask&(bit-1));
 if(mode!=1)l.emit(Load,l.reach(slot));
 if(mode!=0)l.emit(Load,l.reach(slot+1));}
 return;}
 auto&t=l.types;
 int work[16];
 for(int pass=(mode==1);pass<=(mode!=0);pass++){
 int sp=0;work[sp++]=ty;
 U h=pass?0xbb67ae8584caa73bull:0x6a09e667f3bcc908ull;
 U k=pass?0x94d049bb133111ebull:0xbf58476d1ce4e5b9ull;
 while(sp>0){
 int cur=work[--sp];
 if(param(cur)){l.fail(5,x);return;}
 if(cur<Named){h=mixTypeId(h,(U)(unsigned)cur|0x100000000ull,k);continue;}
 if(cur<Composite){
 int id=cur-Named;if(id<0||id>=l.r->nf){l.fail(5,x);return;}
 const Decl&d=l.d[id];
 h=mixTypeId(h,0x400000000ull,k);
 h=mixTypeId(h,d.space,k);
 Token&tk=l.t[d.name];
 h=mixTypeId(h,(U)(unsigned)tk.len|0x500000000ull,k);
 for(int i=0;i<tk.len;i++)h=mixTypeId(h,(unsigned char)l.s[tk.pos+i],k);
 if(d.flags&Priv)h=mixTypeId(h,(U)(unsigned)d.file|0x600000000ull,k);
 continue;}
 int tk=t.kind(cur);
 h=mixTypeId(h,(U)(unsigned)tk|0x200000000ull,k);
 if(tk==ArrayOf||tk==SimdOf){
 h=mixTypeId(h,(U)(unsigned)t.b(cur),k);
 if(sp>=16){l.fail(5,x);return;}
 work[sp++]=t.a(cur);}
 else if(tk==SliceOf||tk==OptionOf||tk==BufOf){
 if(sp>=16){l.fail(5,x);return;}
 work[sp++]=t.a(cur);}
 else if(tk==ResultOf){
 if(sp+2>16){l.fail(5,x);return;}
 work[sp++]=t.b(cur);work[sp++]=t.a(cur);}
 else if(tk==Instance||t.isFn(cur)||tk==Failing||tk==TupleOf){
 int list=(tk==TupleOf||t.isFn(cur))?t.a(cur):t.b(cur),cnt=0;
 for(int q=list;q;q=t.b(q))cnt++;
 h=mixTypeId(h,(U)(unsigned)cnt|0x300000000ull,k);
 if(sp+cnt+(tk!=TupleOf)>16){l.fail(5,x);return;}
 for(int q=list;q;q=t.b(q)){
 if(t.isFn(cur))h=mixTypeId(h,(U)(unsigned)t.kind(q)|0x700000000ull,k);
 work[sp++]=t.a(q);}
 if(t.isFn(cur))work[sp++]=t.b(cur);
 else if(tk!=TupleOf)work[sp++]=t.a(cur);}
 else {l.fail(5,x);return;}}
 if(!h)h=1ull;
 l.emit(Push,0,h);}}
// Default records sort fields by descending alignment. Every field size is
// a multiple of its alignment, so only the final size needs rounding.
// Default enums use a byte tag. Empty alternatives need a separate
// check for payloads whose invalid bit patterns can represent the tag.
// Resolve can borrow pc between match coverage and constant evaluation.
// Keep completed layouts only. The interned type identifies all type arguments.
// A negative key denotes the stricter tagged payload check, so an
// unrestricted record cannot bypass the checks inside an enum.
// A full table may evict an entry, but every lookup checks its exact key.
constexpr int LayoutVisits=256;
// The source size must fit a signed 32-bit byte count, even when only
// queried. Use wide arithmetic until after the final alignment check.
constexpr U MaxLayoutBytes=0x7fffffffULL;
D int layoutSlots(Lower&l){return min(64,l.h->ops/3);}
D void resetLayouts(Lower&l){
 for(int i=0;i<layoutSlots(l);i++)l.h->pc[3*i]=0;}
D int* layoutSlot(Lower&l,int key){
 int n=layoutSlots(l);if(!n)return nullptr;
 unsigned start=(unsigned(key)*2654435761u>>16)%unsigned(n);
 int*table=l.h->pc;
 for(int i=start,left=n;left;left--){
 int*cell=table+3*i;
 if(!*cell||*cell==key)return cell;
 if(++i==n)i=0;}
 return table+3*start;}
// The alignment a record declares with @align(n), else 1. 0 for a layout that is not supported.
D __noinline__ int declaredAlign(Job&g,int id){
 int j=g.heads[id],align=1;if(j<0)return 0;
 while(g.eq(j-1,W("pub"))||g.eq(j-1,W("priv"))||g.eq(j-1,W("linear")))j--;
 for(int a=attributesFrom(g,j);a<j;a++){
 if(g.k(a)=='('){a=g.t[a].mate;continue;}
 if(g.k(a)!='@'||g.k(a+2)!='(')continue;
 bool repr=g.eq(a+1,"repr");
 if(!repr&&!g.eq(a+1,"align"))continue;
 int end=g.t[a+2].mate;
 if(repr&&g.k(end-1)==',')end--;
 // nopad only promises that the layout of C has no padding.
 if(repr&&end==a+6&&g.eq(a+3,"C")&&g.k(a+4)==','&&g.eq(a+5,"nopad"))end=a+4;
 if(end!=a+4)return 0;
 if(repr){if(!(g.d[id].flags&(LikeC|Bare)))return 0;continue;}
 Token n=g.t[a+3];U value=0;
 for(int q=n.pos;q<n.pos+n.len;q++){
 int digit=g.s[q]-'0';if(g.s[q]=='_')continue;
 if(digit<0||digit>9||value>(1u<<29))return 0;
 value=10*value+digit;}
 if(!value||(value&(value-1))||value>(1u<<29))return 0;
 align=int(value);}
 return align;}
// A record with @repr(C) keeps its order, and @align(n) raises its alignment.
D __noinline__ bool recordRule(Lower&l,int id,bool&ordered,int&align){
 Decl&d=l.d[id];align=1;
 if(d.tag!=Struct||d.views||d.fieldAttributes)return false;
 if(!(d.flags&CustomLayout))return true;
 ordered=d.flags&(LikeC|Bare);align=declaredAlign(l,id);
 return align>0&&align<=128;}
// open[0] stands in for the layout of each type parameter and open[1] collects
// the parameters met. Without it a type that depends on one has no layout.
enum LayoutCheck { GeneralLayout, TaggedPayload, NoNiche };
D __noinline__ U naturalLayout(Lower&l,int ty,int&fuel,LayoutCheck check=GeneralLayout,U*open=nullptr){
 if(--fuel<0||stackLow(l.top))return 0;
 if(number(ty))return U(widthOf(ty))*257;
 // A refined type is laid out as its base. What it excludes may encode None or a tag, so
 // inside an Option or a variant its layout is not known here.
 if(int base=l.under(ty);base!=ty)return check==GeneralLayout?naturalLayout(l,base,fuel,check,open):0;
 int kind=l.types.kind(ty);
 if(check==GeneralLayout){
 if(param(ty)){if(!open)return 0;open[1]|=1ull<<(ty-Param);return open[0];}
 if(ty==Unit)return 1;
 if(ty==Bool)return 257;
 if(kind==BufOf)return (24<<8)|8;
 if(kind==SliceOf)return (16<<8)|8;
 // None needs its own tag for numeric records such as md.Span.
 // Some's payload starts at the next aligned offset after that byte.
 if(kind==OptionOf){
 U payload=naturalLayout(l,l.types.a(ty),fuel,NoNiche,open);
 U align=payload&255,size=payload>>8;
 if(!size||size>MaxLayoutBytes-align)return 0;
 return ((size+align)<<8)|align;}}
 // A string's capacity and an enum's unused tags can encode None.
 if(ty==Str)return check==NoNiche?0:(24<<8)|8;
 if(kind==ArrayOf){
 U elem=naturalLayout(l,l.types.a(ty),fuel,check,open),count=unsigned(l.types.b(ty));
 if(!elem||(count&&(elem>>8)>MaxLayoutBytes/count))return 0;
 return ((elem>>8)*count<<8)|(elem&255);}
 // Keep the stricter proof separate from either cached layout.
 // Type IDs fit in 29 bits (Types::make).
 int key=check==NoNiche?(ty|(1<<30)):check==TaggedPayload?-ty:ty;
 int*slot=layoutSlot(l,key);
 if(slot&&*slot==key)return U(unsigned(slot[2]))<<32|unsigned(slot[1]);
 bool tuple=kind==TupleOf;
 int id=tuple?0:l.nominal(ty);if(id<0)return 0;
 Decl&d=l.d[id];bool variants=!tuple&&d.tag==Enum;
 // Blood chooses the narrowest tag. A fieldless enum has no payload
 // to check and no alternate encoding, including inside a record key.
 if(variants&&check==NoNiche)return 0;
 if(variants&&d.count&&d.count<=256&&!d.arity&&!d.fieldAttributes&&!(d.flags&CustomLayout))return 257;
 if(!tuple&&((d.tag!=Struct&&(!variants||check!=GeneralLayout||d.count<2))||d.views||d.fieldAttributes||((variants||check!=GeneralLayout)&&(d.flags&CustomLayout))))return 0;
 bool ordered=tuple||variants;int least=1;
 if(!ordered&&!recordRule(l,id,ordered,least))return 0;
 U size=0,align=least;
 for(int i=0;i<(variants?d.count:1);i++){
 // Fields left, or the rest of a tuple's list.
 int left=tuple?l.types.a(ty):variants?d.width(i):d.count;
 U bytes=0,a=1;
 for(int j=0;left;j++){
 int member=tuple?l.types.a(left):variants?d.params[d.types[i]+j]:d.types[j];
 left=tuple?l.types.b(left):left-1;
 if(!tuple&&d.generics)member=l.instantiate(member,ty);
 U part=naturalLayout(l,member,fuel,variants?TaggedPayload:check,open);
 if(!part)return 0;
 // Unlike default records, a variant, tuple or C record keeps its order. Pad
 // before each field, then round the complete payload below.
 U fieldAlign=part&255;
 if(ordered)bytes=(bytes+fieldAlign-1)&~(fieldAlign-1);
 if(bytes>MaxLayoutBytes||(part>>8)>MaxLayoutBytes-bytes)return 0;
 bytes+=part>>8;if(fieldAlign>a)a=fieldAlign;}
 if(variants&&!bytes)return 0;
 bytes=((bytes+a-1)&~(a-1))+(variants?a:0);
 if(bytes>size)size=bytes;
 if(a>align)align=a;}
 size=(size+align-1)&~(align-1);
 if(size>MaxLayoutBytes)return 0;
 U packed=(size<<8)|align;
 // A descendant can occupy the former empty slot during recursion.
 slot=layoutSlot(l,key);
 if(slot){slot[0]=key;slot[1]=int(packed);slot[2]=int(packed>>32);}
 return packed;}
D void layoutStep(Lower&l,int op,U value){l.emit(Push,0,value);l.emit(op,U64);}
D void layoutAlign(Lower&l){layoutStep(l,'&',255);layoutStep(l,'+',1);}
D void layoutWord(Lower&l,int ty,int x,int mode){
 unsigned bit=1u<<(ty-Param);
 bool impl=l.self->owner>=0&&l.d[l.self->owner].tag==Impl;
 unsigned mask=impl?l.d[l.self->owner].layouts:l.self->layouts;
 if(!(mask&bit)){l.fail(5,x);return;}
 if(impl){
 Decl&o=l.d[l.self->owner];
 l.emit(Load,l.reach(l.self->inputs()-1));l.emit(Field,l.d[l.self->home].ops);
 l.emit(Field,o.bounds+__popc(mask&(bit-1)));}
 else{
 int slot=l.self->count+l.self->bounds+l.self->needs+__popc(mask&(bit-1));
 l.emit(Load,l.reach(slot));}
 if(mode==LayoutSize){l.emit(Push,0,8);l.emit(Num::Shr,U64);}
 if(mode==LayoutAlign)layoutAlign(l);}
// Leaves the layout word of a type on the stack. Parts that do not depend on a
// type parameter are added up here, the others when the program runs.
D __noinline__ void openLayout(Lower&l,int ty,int x,int&fuel){
 if(l.r->error)return;
 if(stackLow(l.top)){l.fail(8,x);return;}
 if(param(ty)){layoutWord(l,ty,x,LayoutBoth);return;}
 if(U known=naturalLayout(l,ty,fuel)){l.emit(Push,0,known-1);return;}
 auto&t=l.types;int kind=t.kind(ty);
 if(kind==ArrayOf){
 openLayout(l,t.a(ty),x,fuel);
 int part=l.hidden(U64);l.emit(Store,part);
 l.emit(Load,part);layoutStep(l,'&',~255ull);layoutStep(l,'*',unsigned(t.b(ty)));
 l.emit(Load,part);layoutStep(l,'&',255);l.emit('|',U64);return;}
 bool ordered=kind==TupleOf;int id=ordered?-1:l.nominal(ty),least=1;
 if(fuel<=0||(!ordered&&(id<0||!recordRule(l,id,ordered,least)))){l.fail(5,x);return;}
 int left=id<0?t.a(ty):l.d[id].count,total=-1,masks=-1;
 // The word of a record with one field is the word of that field.
 if(id>=0&&left==1&&least==1){openLayout(l,l.instantiate(l.d[id].types[0],ty),x,fuel);return;}
 U fixed=0,mask=least-1;
 for(int j=0;left&&!l.r->error;j++){
 int member=id<0?t.a(left):l.instantiate(l.d[id].types[j],ty);
 left=id<0?t.b(left):left-1;
 if(U known=naturalLayout(l,member,fuel)){
 U pad=(known&255)-1;mask|=pad;known>>=8;
 if(ordered&&total>=0){
 l.emit(Load,total);
 if(pad){layoutStep(l,'+',pad);layoutStep(l,'&',~pad);}
 layoutStep(l,'+',known);l.emit(Store,total);}
 else{
 if(ordered)fixed=(fixed+pad)&~pad;
 fixed+=known;if(fixed>MaxLayoutBytes){l.fail(5,x);return;}}
 continue;}
 openLayout(l,member,x,fuel);
 int part=l.hidden(U64);l.emit(Store,part);
 bool first=total<0;
 if(first){total=l.hidden(U64);masks=l.hidden(U64);l.emit(Push,0,ordered?fixed:0);}
 else l.emit(Load,total);
 if(ordered&&(!first||fixed)){
 l.emit(Load,part);layoutStep(l,'&',255);l.emit('+',U64);
 l.emit(Load,part);layoutStep(l,'&',255);layoutStep(l,'^',~0ull);l.emit('&',U64);}
 l.emit(Load,part);layoutStep(l,Num::Shr,8);l.emit('+',U64);l.emit(Store,total);
 l.emit(Load,part);if(!first){l.emit(Load,masks);l.emit('|',U64);}
 l.emit(Store,masks);}
 if(total<0){l.fail(5,x);return;}
 l.emit(Load,masks);layoutStep(l,'|',mask);layoutStep(l,'&',255);l.emit(Store,masks);
 l.emit(Load,total);if(!ordered&&fixed)layoutStep(l,'+',fixed);
 l.emit(Load,masks);l.emit('+',U64);
 l.emit(Load,masks);layoutStep(l,'^',~0ull);l.emit('&',U64);
 layoutStep(l,Num::Shl,8);l.emit(Load,masks);l.emit('|',U64);}
// The layout of an open type whose parameters all have the given one, or 0. With
// several parameters it is a bound: the largest of them is checked as well.
D __noinline__ U openBound(Lower&l,int ty,U word){
 U open[2]={word,0},packed=0;
 for(int pass=0;pass<2;pass++){
 resetLayouts(l);int fuel=LayoutVisits;
 packed=naturalLayout(l,ty,fuel,GeneralLayout,open);
 if(__popcll(open[1])<2)break;
 open[0]=(word&~255ull)|128;}
 return packed;}
D __noinline__ void openRecordLayout(Lower&l,int ty,int x,int mode){
 if(mode!=LayoutBoth){
 Members&links=l.self->labels;int j=1;
 for(;j<=links[0];j+=3)if(links[j]==-1&&links[j+2]==ty)break;
 if(j>links[0]){l.fail(5,x);return;}}
 resetLayouts(l);int fuel=LayoutVisits;
 openLayout(l,ty,x,fuel);
 if(mode==LayoutSize)layoutStep(l,Num::Shr,8);
 if(mode==LayoutAlign)layoutAlign(l);}
D __noinline__ void emitLayout(Lower&l,int ty,int x,int mode){
 if(param(ty)){layoutWord(l,ty,x,mode);return;}
 auto&t=l.types;
 U count=1;int whole=ty;
 while(t.kind(ty)==ArrayOf){
 unsigned n=t.b(ty);
 if(n&&count>((~0ull>>8)/n)){l.fail(5,x);return;}
 count*=n;ty=t.a(ty);}
 ty=l.under(ty);
 if(t.kind(ty)==Instance){
 int id=l.nominal(ty);
 if(id>=0&&l.d[id].space==StdSyncSpace&&l.eq(l.d[id].name,"Atomic")){
 ty=t.a(t.b(ty));if(ty!=Bool&&!number(ty)&&!param(ty)){l.fail(5,x);return;}}}
 U size,alignment;
 if(ty==Unit){size=0;alignment=1;}
 else if(ty==Bool)size=alignment=1;
 else if(number(ty))size=alignment=widthOf(ty);
 else if(ty==Str){size=24;alignment=8;}
 else if(t.kind(ty)==SliceOf){size=16;alignment=8;}
 else {
 int align=1,bytes=l.sizeC(ty,align);
 if(bytes<0){
 if(l.r->error)return;
 resetLayouts(l);int fuel=LayoutVisits;U packed=naturalLayout(l,ty,fuel);
 if(!packed){openRecordLayout(l,whole,x,mode);return;}
 size=packed>>8;alignment=packed&255;}
 else{size=bytes;alignment=align;}}
 if(size&&count>MaxLayoutBytes/size){l.fail(5,x);return;}
 size*=count;
 l.emit(Push,0,mode==LayoutSize?size:mode==LayoutAlign?alignment:(size<<8)|(alignment-1));}
// Check each concrete binding through the same calls that will pass
// its layout word. A type around the parameter has a layout of its own.
// Borrow unissued IR for the queue. Revisiting the same binding with the
// same size is harmless. Growing cycles stop at the queue or visit limit.
D __noinline__ bool fitsLayouts(Lower&l,int dest,int slot,U word){
 Op*queue=l.h->ir+l.h->no;
 int cap=l.h->ops-l.h->no;
 if(!cap)return false;
 queue[0]={dest,slot,word};
 int fuel=LayoutVisits;
 for(int i=0,n=1;i<n;i++){
 Op cur=queue[i];Members&links=l.d[cur.op].labels;
 if(links[0]<0)return false;
 for(int j=1;j<=links[0];j+=3){
 int pair=links[j+1];if(pair%MaxFields!=cur.a)continue;
 int id=links[j],k=pair/MaxFields;
 if(id>=0&&!(l.d[id].layouts>>k&1))continue;
 U packed=cur.val;
 if(int ty=links[j+2]){
 packed=openBound(l,ty,packed);
 if(!packed)return false;}
 if(id<0||!(l.d[id].wrappedLayouts>>k&1))continue;
 int q=0;
 while(q<n&&(queue[q].op!=id||queue[q].a!=k||queue[q].val!=packed))q++;
 if(q==n){if(n>=cap||--fuel<0)return false;queue[n++]={id,k,packed};}}}
 return true;}
// Whether std.sync gets the layout of one word for ty: a type whose layout in Blood is not known here,
// such as a record with an Option. Every cell of std.sync holds one word, all payloads of Shared boxes start
// at the same offset (see shared_off_for in runtimeBody), and nobody else learns the size.
D __noinline__ bool wordCell(Lower&l,int dest,int ty){
 if(param(ty)||l.d[dest].space!=StdSyncSpace)return false;
 int align=1;if(l.sizeC(ty,align)>=0||l.r->error)return false;
 U open[2]={(8<<8)|8,0};resetLayouts(l);int fuel=LayoutVisits;
 return !naturalLayout(l,ty,fuel,GeneralLayout,open);}
D __noinline__ int layoutArguments(Lower&l,int dest,const int*bound,int x){
 unsigned mask=l.d[dest].layouts;
 for(unsigned bits=mask;bits&&!l.r->error;bits&=bits-1){
 int slot=__ffs(bits)-1,ty=bound[slot],start=l.h->no;
 if(wordCell(l,dest,ty))l.emit(Push,0,(8<<8)|7);
 else emitLayout(l,ty,x,LayoutBoth);
 if(l.r->error)break;
 if(l.h->no==start+1&&l.h->ir[start].op==Push){
 if((l.d[dest].wrappedLayouts>>slot&1)&&!fitsLayouts(l,dest,slot,l.h->ir[start].val+1))l.fail(8,x);}
 else if(!param(ty)||(l.d[dest].wrappedLayouts>>slot&1)){
 // An inferred binding missed by parse must not bypass size validation.
 Members&links=l.self->labels;int j=1;
 int wrapper=param(ty)?0:ty;
 for(;j<=links[0];j+=3)
 if(links[j]==dest&&links[j+2]==wrapper&&(wrapper?links[j+1]/MaxFields==slot:links[j+1]==slot*MaxFields+ty-Param))break;
 // Passing the bare parameter on without a recorded edge is safe
 // only if even the largest possible input fits the entire chain.
 if(j>links[0]&&(wrapper||!fitsLayouts(l,dest,slot,MaxLayoutBytes<<8|128)))l.fail(5,x);}}
 unsigned tmask=l.d[dest].typeIds;
 for(unsigned bits=tmask;bits&&!l.r->error;bits&=bits-1)
 emitTypeId(l,bound[__ffs(bits)-1],x,2);
 return __popc(mask)+2*__popc(tmask);}
