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
// Pass 0 and 1 make the two words of a type id, each with its own seed and odd multiplier.
D U typeIdFactor(int pass){return pass?0x94d049bb133111ebull:0xbf58476d1ce4e5b9ull;}
// Adds the id of a part to that of the type around it. typePart also emits this, for a part only known at run time.
D U joinTypeId(U h,U v,int pass){h=(h^v)*typeIdFactor(pass);return h^h>>32;}
// The id of a type parameter, which the function or its impl gets as two hidden words.
D void loadTypeId(Lower&l,int ty,int x,int pass){
 unsigned bit=1u<<(ty-Param);
 bool impl=l.self->owner>=0&&l.d[l.self->owner].tag==Impl;
 Decl&o=impl?l.d[l.self->owner]:*l.self;
 if(!(o.typeIds&bit)){l.fail(5,x);return;}
 int word=o.bounds+__popc(o.layouts)+2*__popc(o.typeIds&(bit-1))+pass;
 if(!impl){l.emit(Load,l.reach(o.count+o.needs+word));return;}
 l.emit(Load,l.reach(l.self->inputs()-1));l.emit(Field,l.d[l.self->home].ops);l.emit(Field,word);}
// One word of the id of ty. Returns true with the word in h. When ty mentions a type parameter, it emits code
// that leaves the word on the stack instead and returns false. none has no binding for any parameter.
D __noinline__ bool typePart(Lower&l,int ty,int x,int pass,U&h,const int*none,int level=0){
 h=pass?0xbb67ae8584caa73bull:0x6a09e667f3bcc908ull;
 if(param(ty)){loadTypeId(l,ty,x,pass);return false;}
 if(level>8||stackLow(l.top)){l.fail(8,x);return true;}
 const U k=typeIdFactor(pass);auto&t=l.types;
 if(ty<Named){h=mixTypeId(h,(U)(unsigned)ty|0x100000000ull,k);return true;}
 if(ty<Composite){
 int id=ty-Named;if(id<0||id>=l.r->nf){l.fail(5,x);return true;}
 const Decl&d=l.d[id];
 h=mixTypeId(h,0x400000000ull,k);
 h=mixTypeId(h,d.space,k);
 Token&tk=l.t[d.name];
 h=mixTypeId(h,(U)(unsigned)tk.len|0x500000000ull,k);
 for(int i=0;i<tk.len;i++)h=mixTypeId(h,(unsigned char)l.s[tk.pos+i],k);
 if(d.flags&Priv)h=mixTypeId(h,(U)(unsigned)d.file|0x600000000ull,k);
 return true;}
 // What is fixed comes first: the kind, a length, or how many parts there are and how a function takes each.
 int kind=t.kind(ty),list=0,first=0;bool fn=t.isFn(ty);
 h=mixTypeId(h,(U)(unsigned)kind|0x200000000ull,k);
 if(kind==ArrayOf||kind==SimdOf){h=mixTypeId(h,(U)(unsigned)t.b(ty),k);first=t.a(ty);}
 else if(kind==SliceOf||kind==OptionOf||kind==BufOf||kind==ResultOf)first=t.a(ty);
 else if(fn||kind==TupleOf||kind==Instance||kind==Failing){
 list=fn||kind==TupleOf?t.a(ty):t.b(ty);first=fn?t.b(ty):kind==TupleOf?0:t.a(ty);
 int n=0;
 for(int q=list;q;q=t.b(q),n++)if(fn)h=mixTypeId(h,(U)(unsigned)t.kind(q)|0x700000000ull,k);
 h=mixTypeId(h,(U)(unsigned)n|0x300000000ull,k);}
 else{l.fail(5,x);return true;}
 bool known=true;
 auto part=[&](int of){
 if(known&&l.open(of,none)){l.emit(Push,0,h);known=false;}
 U v;bool fixed=typePart(l,of,x,pass,v,none,level+1);
 if(known){h=joinTypeId(h,v,pass);return;}
 if(fixed)l.emit(Push,0,v);
 l.emit('^',U64);l.emit(Push,0,k);l.emit(Num::Intrinsic,U64,Num::WrapMul);
 l.emit(Dup);l.emit(Push,0,32);l.emit(Num::Intrinsic,U64,Num::WrapShr);l.emit('^',U64);};
 if(first)part(first);
 if(kind==ResultOf)part(t.b(ty));
 for(int q=list;q&&!l.r->error;q=t.b(q))part(t.a(q));
 return known;}
// Deterministic structural type id. It never uses the number of an interned type, which differs between requests.
// mode 0 and 1 ask for one word, 2 for both.
D __noinline__ void emitTypeId(Lower&l,int ty,int x,int mode){
 const int none[MaxFields]={};
 for(int pass=mode==1;pass<=(mode!=0)&&!l.r->error;pass++){
 U h;if(typePart(l,ty,x,pass,h,none))l.emit(Push,0,h);}}
// Default records sort fields by descending alignment. Every field size is
// a multiple of its alignment, so only the final size needs rounding.
// Resolve can borrow pc between match coverage and constant evaluation.
// Keep completed layouts only. The interned type identifies all type arguments.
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
// heads starts at base. A retained struct or enum still has its tokens,
// with name pointing at the last component of a possibly dotted path.
D int layoutKeyword(Job&g,int id){
 if(id>=g.base)return g.heads[id];
 int p=g.d[id].name;
 while(p>1&&g.k(p-1)=='.')p-=2;
 if(p<1||!(g.eq(p-1,W("struct"))||g.eq(p-1,W("enum"))))return -1;
 return p-1;}
// The alignment a record declares with @align(n), else 1. 0 for a layout that is not supported.
D __noinline__ int declaredAlign(Job&g,int id){
 int j=layoutKeyword(g,id),align=1;if(j<0)return 0;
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
 if(d.tag!=Struct||d.fieldAttributes)return false;
 if(!(d.flags&CustomLayout))return true;
 ordered=d.flags&(LikeC|Bare);align=declaredAlign(l,id);
 return align>0&&align<=128;}
// Blood 0.0.26 std/num.blood excludes one endpoint of these ranges.
// Do not infer a spare value for arbitrary predicate functions.
D __noinline__ bool oneSpare(Lower&l,Decl&d){
 if(d.tag!=Refined||d.space!=StdSpace)return false;
 int x=d.name;
 switch(d.types[0]){
 case Byte:return l.eq(x,"NonZeroU8")||l.eq(x,"NonMaxU8");
 case U16:return l.eq(x,"NonZeroU16")||l.eq(x,"NonMaxU16");
 case U32:return l.eq(x,"NonZeroU32")||l.eq(x,"NonMaxU32");
 case U64:return l.eq(x,"NonZeroU64")||l.eq(x,"NonMaxU64");
 default:return false;}}
// std/mem/box.blood marks the native handle with @align(4). Its buf
// field describes the bootstrap implementation, not the native layout.
// This recognition is only for source layout. sizeC and raw access still
// require their own representation checks.
D __noinline__ bool nativeBox(Lower&l,int id){
 if(id<0)return false;
 Decl&d=l.d[id];
 // Retained declarations have tokens but no entry in the request's
 // heads array. Verify @align(4) pub struct std.Box at the retained name.
 int x=d.name;
 return x>=9&&d.space==StdSpace&&d.tag==Struct&&d.generics==1&&d.count==1&&
   (d.flags&CustomLayout)&&!d.fieldAttributes&&!d.views&&l.eq(d.name,"Box")&&
   l.eq(d.fields[0],"slot")&&l.types.kind(d.types[0])==BufOf&&
   l.types.a(d.types[0])==Param&&l.k(x-9)=='@'&&l.eq(x-8,"align")&&
   l.k(x-7)=='('&&l.eq(x-6,"4")&&l.k(x-5)==')'&&l.eq(x-4,W("pub"))&&
   l.eq(x-3,W("struct"))&&l.eq(x-2,"std")&&l.k(x-1)=='.';}
// On a fieldless enum, @std.Name(text: "...") changes only the spelling.
// Check every attribute, including stacked ones, before ignoring it.
D __noinline__ bool labelAttributes(Lower&l,Decl&d){
 for(int j=0;j<d.count;j++){
 int at=d.fields[j]-1;
 while(l.k(at)==')'){
 int q=l.t[at].mate;
 if(q<5||at!=q+6||l.k(q-4)!='@'||!l.eq(q-3,"std")||l.k(q-2)!='.'||
    !l.eq(q-1,"Name")||!l.eq(q+1,"text")||l.k(q+2)!=':'||
    l.k(q+3)!='"'||l.k(q+4)!=Text||l.k(q+5)!='"')return false;
 at=q-5;}
 if(l.k(at)!=','&&l.k(at)!='{')return false;}
 return true;}
// Interior-mutable records do not inherit the spare values of their field.
D __noinline__ bool interiorMutable(Lower&l,Decl&d){
 int at=d.name;
 while(at>=2&&l.k(at-1)=='.')at-=2;
 if(at<1)return false;
 at--;
 while(l.eq(at-1,W("pub"))||l.eq(at-1,W("priv"))||l.eq(at-1,W("linear")))at--;
 for(int q=attributesFrom(l,at);q<at;q++){
 if(l.k(q)=='('){q=l.t[q].mate;continue;}
 if(l.k(q)=='@'&&l.eq(q+1,"interior_mut"))return true;}
 return false;}
// open[0] stands in for the layout of each type parameter and open[1] collects
// the parameters met. Without it a type that depends on one has no layout.
D __noinline__ U naturalLayout(Lower&l,int ty,int&fuel,U*open=nullptr);
// Blood keeps the tag of an enum inside the payload of one variant when it can: every variant has at
// most one field, one of them is larger than the others and has unused bit patterns, and the others fit
// in front of the word with those patterns. hidden() returns that variant, -1 for an enum with a tag of
// its own, and -2 when that is not known. left is the number of patterns that stay unused after it.
// spare() returns the unused patterns of a type, -1 when not known. room is the space before them.
constexpr int KnownSpares=254; // of a length or an address: at least so many, more were not measured
D __noinline__ int spare(Lower&l,int ty,int&fuel,int&room,U*open);
D __noinline__ int hidden(Lower&l,int id,int ty,int&fuel,int&room,int&left,U*open){
 Decl&d=l.d[id];left=room=0;int best=-1;U most=0,next=0,align=1;
 for(int i=0;i<d.count;i++){
 if(d.width(i)>1)return -1;
 if(!d.width(i))continue;
 int member=d.params[d.types[i]];
 if(d.generics)member=l.instantiate(member,ty);
 U part=naturalLayout(l,member,fuel,open);if(!part)return -2;
 if((part&255)>align)align=part&255;
 part>>=8;
 if(best<0||part>most){if(best>=0)next=most;most=part;best=i;}
 else if(part>next)next=part;}
 if(best<0)return -1;
 // Even a payload of no size needs room, so beside a bool or a Box it gives the enum a tag.
 int others=0;for(int i=0;i<d.count;i++)others+=i!=best&&d.width(i);
 int member=d.params[d.types[best]];
 if(d.generics)member=l.instantiate(member,ty);
 int n=spare(l,member,fuel,room,open);
 if(n<=0)return n<0?-2:-1;
 if(others&&(!room||next>U(room)))return -1;
 if(d.count-1>n)return room?-2:-1;
 // With a part aligned to 16 bytes the size is the same either way, but what stays unused is not known.
 left=align>8?-1:n-(d.count-1);return best;}
D __noinline__ int spare(Lower&l,int ty,int&fuel,int&room,U*open){
 if(--fuel<0||stackLow(l.top))return -1;
 room=0;
 if(ty==Unit||number(ty))return 0;
 if(ty==Bool)return 254;
 if(param(ty))return -1;
 int kind=l.types.kind(ty);
 if(ty==Str||kind==BufOf){room=16;return KnownSpares;}
 if(kind==SliceOf){room=8;return KnownSpares;}
 if(kind==ArrayOf||kind==TupleOf||kind==SimdOf)return 0;
 if(kind==OptionOf){int n=spare(l,l.types.a(ty),fuel,room,open);return n>0?n-1:n;}
 int id=l.nominal(ty);if(id<0)return -1;
 if(nativeBox(l,id))return 16;
 Decl&d=l.d[id];
 if(d.tag==Refined)return oneSpare(l,d)?1:-1;
 if(d.tag==Enum){
 if(d.flags&CustomLayout||(d.fieldAttributes&&(d.arity||!labelAttributes(l,d))))return -1;
 if(!d.arity)return d.count<=256?256-d.count:-1;
 int left;int at=hidden(l,id,ty,fuel,room,left,open);
 return at==-2?-1:at<0?0:left;}
 if(d.tag!=Struct)return -1;
 if(d.count!=1||interiorMutable(l,d))return 0;
 int n=spare(l,d.generics?l.instantiate(d.types[0],ty):d.types[0],fuel,room,open);
 // With @repr or @align only the absence of spare values is certain.
 return n&&(d.flags&CustomLayout||d.fieldAttributes)?-1:n;}
// Puts a field of layout part behind the first bytes. Unlike default records, a variant, tuple or C record keeps its
// order and pads before each field. The caller rounds the complete payload.
D __forceinline__ bool placeField(U part,bool ordered,U&bytes,U&align){
 U a=part&255;
 if(ordered)bytes=(bytes+a-1)&~(a-1);
 if(bytes>MaxLayoutBytes||(part>>8)>MaxLayoutBytes-bytes)return false;
 bytes+=part>>8;if(a>align)align=a;
 return true;}
// A field may require more alignment than its size provides. In a default
// struct, Blood places fields by descending alignment, then descending size.
// For each alignment only the smallest field (last in its group) can leave
// its tail unpadded. Equal sizes are interchangeable for this calculation.
D __noinline__ U alignedRecord(Lower&l,int id,int ty,int&fuel,U*open){
 if(stackLow(l.top))return 0;
 Decl&d=l.d[id];
 bool ordered=d.flags&LikeC;
 int least=d.flags&CustomLayout?declaredAlign(l,id):1;
 if(!least||least>128||d.flags&Bare)return 0;
 U size=0,align=least,groups[8]={};
 unsigned tail[8]={},seen=0;
 for(int j=0;j<d.count;j++){
 int pos=d.fields[j];
 if(l.eq(pos-1,W("pub"))||l.eq(pos-1,W("priv")))pos--;
 int at=attributesFrom(l,pos),want=1;
 if(at<pos){
 if(!l.eq(at+1,"align")||l.k(at+2)!='('||l.t[at+2].mate!=pos-1)return 0;
 want=fieldAlignment(l,at+2);if(!want||want>128)return 0;}
 int member=d.generics?l.instantiate(d.types[j],ty):d.types[j];
 U part=naturalLayout(l,member,fuel,open);if(!part)return 0;
 unsigned a=max(want,int(part&255));
 if(ordered){if(!placeField((part&~255ull)|a,true,size,align))return 0;continue;}
 if(a>align)align=a;
 int k=__ffs(a)-1;
 unsigned bytes=part>>8;
 if(!(seen&a)||bytes<tail[k])tail[k]=bytes;seen|=a;
 groups[k]+=((U(bytes)+a-1)&~U(a-1));}
 for(int k=7;k>=0;k--)if(seen&(1u<<k)){
 U mask=(1u<<k)-1;
 size=((size+mask)&~mask)+groups[k]-((-U(tail[k]))&mask);}
 size=(size+align-1)&~(align-1);
 return size>MaxLayoutBytes?0:(size<<8)|align;}
// The enum part of naturalLayout, for up to 256 variants with payloads. On its own, so that a record in a record does
// not pay for its locals on the stack.
D __noinline__ U enumLayout(Lower&l,int id,int ty,int&fuel,U*open){
 int room,left,at=hidden(l,id,ty,fuel,room,left,open);if(at==-2)return 0;
 Decl&d=l.d[id];U size=0,align=1;
 for(int i=0;i<d.count;i++){
 U bytes=0,a=1;
 for(int j=0;j<d.width(i);j++){
 int member=d.params[d.types[i]+j];
 if(d.generics)member=l.instantiate(member,ty);
 U part=naturalLayout(l,member,fuel,open);
 if(!part||!placeField(part,true,bytes,a))return 0;}
 // Each variant pads a tag to its own payload alignment.
 bytes=((bytes+a-1)&~(a-1))+(at<0?a:0);
 if(bytes>size)size=bytes;
 if(a>align)align=a;}
 return (((size+align-1)&~(align-1))<<8)|align;}
D __noinline__ U naturalLayout(Lower&l,int ty,int&fuel,U*open){
 if(--fuel<0||stackLow(l.top))return 0;
 if(number(ty))return U(widthOf(ty))*257;
 if(int base=l.under(ty);base!=ty)return naturalLayout(l,base,fuel,open);
 int kind=l.types.kind(ty);
 if(param(ty)){if(!open)return 0;open[1]|=1ull<<(ty-Param);return open[0];}
 if(ty==Unit)return 1;
 if(ty==Bool)return 257;
 if(ty==Str||kind==BufOf)return (24<<8)|8;
 if(kind==SliceOf)return (16<<8)|8;
 // Up to 16 lanes a vector is aligned to its size, 16 bytes at most. Longer ones are laid out as arrays of their lanes.
 if(kind==SimdOf){
 int part=l.types.a(ty),lanes=l.types.b(ty);U bytes=U(part==Bool?1:widthOf(part))*lanes;
 return bytes<<8|(part==Bool?1:lanes>16?widthOf(part):min(16,int(bytes)));}
 // None is an unused pattern of the payload, or a tag before it, at the next aligned offset.
 if(kind==OptionOf){
 U payload=naturalLayout(l,l.types.a(ty),fuel,open);
 U align=payload&255,size=payload>>8;
 if(!payload||size>MaxLayoutBytes-align)return 0;
 int room,n=spare(l,l.types.a(ty),fuel,room,open);
 return n<0?0:n?payload:((size+align)<<8)|align;}
 if(kind==ArrayOf){
 U elem=naturalLayout(l,l.types.a(ty),fuel,open),count=unsigned(l.types.b(ty));
 if(!elem||(count&&(elem>>8)>MaxLayoutBytes/count))return 0;
 return ((elem>>8)*count<<8)|(elem&255);}
 // Type IDs fit in 29 bits (Types::make).
 int*slot=layoutSlot(l,ty);
 if(slot&&*slot==ty)return U(unsigned(slot[2]))<<32|unsigned(slot[1]);
 bool tuple=kind==TupleOf;
 int id=tuple?0:l.nominal(ty);if(id<0)return 0;
 Decl&d=l.d[id];bool variants=!tuple&&d.tag==Enum;
 if(!tuple&&nativeBox(l,id))return (8<<8)|8;
 if(!tuple&&((d.tag!=Struct&&!variants)||(variants&&d.fieldAttributes&&(d.arity||!labelAttributes(l,d)))||(variants&&(!d.count||d.count>256||d.flags&CustomLayout))))return 0;
 // Blood chooses the narrowest tag.
 if(variants&&!d.arity)return 257;
 U size=0,align=1;
 if(variants||(!tuple&&d.fieldAttributes)){
 U whole=variants?enumLayout(l,id,ty,fuel,open):alignedRecord(l,id,ty,fuel,open);if(!whole)return 0;
 size=whole>>8;align=whole&255;}
 else{
 bool ordered=tuple;int least=1;
 if(!ordered&&!recordRule(l,id,ordered,least))return 0;
 align=least;
 // Fields left, or the rest of a tuple's list.
 int left=tuple?l.types.a(ty):d.count;
 for(int j=0;left;j++){
 int member=tuple?l.types.a(left):d.types[j];
 left=tuple?l.types.b(left):left-1;
 if(!tuple&&d.generics)member=l.instantiate(member,ty);
 U part=naturalLayout(l,member,fuel,open);
 if(!part||!placeField(part,ordered,size,align))return 0;}
 size=(size+align-1)&~(align-1);}
 if(size>MaxLayoutBytes)return 0;
 U packed=(size<<8)|align;
 // A descendant can occupy the former empty slot during recursion.
 slot=layoutSlot(l,ty);
 if(slot){slot[0]=ty;slot[1]=int(packed);slot[2]=int(packed>>32);}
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
 if(mode==LayoutSize){
 layoutStep(l,Num::Shr,8);
 // std.hot stores every payload as one whole word behind its header. Only its own functions use this size:
 // to allocate, to compare with the size a box was made with, and to wipe. All of them round it alike.
 if(l.home==StdHotSpace){layoutStep(l,'+',7);layoutStep(l,'&',~7ull);}}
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
 packed=naturalLayout(l,ty,fuel,open);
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
// found: the layout of ty if wordCell has worked it out already, else 0.
D __noinline__ void emitLayout(Lower&l,int ty,int x,int mode,U found=0){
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
 U packed=ty==whole?found:0;
 if(!packed){resetLayouts(l);int fuel=LayoutVisits;packed=naturalLayout(l,ty,fuel);}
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
// Whether openLayout can add up the layout of ty when the program runs. It can't for an enum or Option around a type
// parameter: where its tag goes depends on that type.
D __noinline__ bool addable(Lower&l,int ty,int&fuel){
 if(param(ty)||naturalLayout(l,ty,fuel))return true;
 auto&t=l.types;int kind=t.kind(ty);
 if(fuel<=0||stackLow(l.top))return false;
 if(kind==ArrayOf)return addable(l,t.a(ty),fuel);
 bool ordered=kind==TupleOf;int id=ordered?-1:l.nominal(ty),least=1;
 if(!ordered&&(id<0||!recordRule(l,id,ordered,least)))return false;
 int left=id<0?t.a(ty):l.d[id].count;
 for(int j=0;left;j++){
 int member=id<0?t.a(left):l.instantiate(l.d[id].types[j],ty);
 left=id<0?t.b(left):left-1;
 if(!addable(l,member,fuel))return false;}
 return true;}
// Whether std.sync gets the layout of one word for ty: a type whose layout in Blood is not known here,
// or one smaller than a word. Every cell of std.sync holds one word, all payloads of Shared boxes start
// at the same offset (see shared_off_for in runtimeBody), and nobody else learns the size.
// found gets the layout if it was worked out and depends on no type parameter.
D __noinline__ bool wordCell(Lower&l,int dest,int ty,U&found){
 if(param(ty)||l.d[dest].space!=StdSyncSpace)return false;
 int align=1;if(l.sizeC(ty,align)>=0||l.r->error)return false;
 U open[2]={(8<<8)|8,0};resetLayouts(l);int fuel=LayoutVisits;
 U packed=naturalLayout(l,ty,fuel,open);
 if((packed>>8)<8)return true;
 if(!open[1]){found=packed;return false;}
 // With a word for each parameter there is a layout. emitLayout needs the one with their own.
 resetLayouts(l);fuel=LayoutVisits;
 return !addable(l,ty,fuel);}
D __noinline__ int layoutArguments(Lower&l,int dest,const int*bound,int x){
 unsigned mask=l.d[dest].layouts;
 for(unsigned bits=mask;bits&&!l.r->error;bits&=bits-1){
 int slot=__ffs(bits)-1,ty=bound[slot],start=l.h->no;
 U found=0;
 if(wordCell(l,dest,ty,found))l.emit(Push,0,(8<<8)|7);
 else emitLayout(l,ty,x,LayoutBoth,found);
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
