#pragma once
// Blood source layout is independent of the backend's word-strided storage.
// Pack the byte size above the low byte containing the alignment.
enum {LayoutBoth,LayoutSize,LayoutAlign};
// Default records sort fields by descending alignment. Every field size is
// a multiple of its alignment, so only the final size needs rounding.
// For enums restrict payloads to numbers and numeric records (no niches).
// Resolve can borrow pc between match coverage and constant evaluation.
// Keep completed layouts only. The interned type identifies all type arguments.
// A negative key denotes the stricter numeric-only payload check, so an
// unrestricted record cannot bypass the no-niches requirement in an enum.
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
D __noinline__ U naturalLayout(Lower&l,int ty,int&fuel,bool numeric=false){
 if(--fuel<0||stackLow(l.top))return 0;
 if(number(ty))return U(widthOf(ty))*257;
 int kind=l.types.kind(ty);
 if(!numeric){
 if(ty==Unit)return 1;
 if(ty==Bool)return 257;
 if(ty==Str||kind==BufOf)return (24<<8)|8;
 if(kind==SliceOf)return (16<<8)|8;}
 if(kind==ArrayOf){
 U elem=naturalLayout(l,l.types.a(ty),fuel,numeric),count=unsigned(l.types.b(ty));
 if(!elem||(count&&(elem>>8)>MaxLayoutBytes/count))return 0;
 return ((elem>>8)*count<<8)|(elem&255);}
 int key=numeric?-ty:ty;
 int*slot=layoutSlot(l,key);
 if(slot&&*slot==key)return U(unsigned(slot[2]))<<32|unsigned(slot[1]);
 bool tuple=kind==TupleOf;
 int id=tuple?0:l.nominal(ty);if(id<0)return 0;
 Decl&d=l.d[id];bool variants=!tuple&&d.tag==Enum;
 if(!tuple&&((d.tag!=Struct&&(!variants||numeric||d.count<2))||d.views||d.fieldAttributes||(d.flags&CustomLayout)))return 0;
 U size=0,align=1;
 for(int i=0;i<(variants?d.count:1);i++){
 // Fields left, or the rest of a tuple's list.
 int left=tuple?l.types.a(ty):variants?d.width(i):d.count;
 U bytes=0,a=1;
 for(int j=0;left;j++){
 int member=tuple?l.types.a(left):variants?d.params[d.types[i]+j]:d.types[j];
 left=tuple?l.types.b(left):left-1;
 if(!tuple&&d.generics)member=l.instantiate(member,ty);
 U part=naturalLayout(l,member,fuel,variants||numeric);
 if(!part)return 0;
 // Unlike default records, a variant or tuple keeps its order. Pad
 // before each field, then round the complete payload below.
 U fieldAlign=part&255;
 if(variants||tuple)bytes=(bytes+fieldAlign-1)&~(fieldAlign-1);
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
D void layoutWord(Lower&l,int ty,int x,int mode){
 unsigned bit=1u<<(ty-Param),mask=l.self->layouts;
 if(!(mask&bit)){l.fail(5,x);return;}
 int slot=l.self->count+l.self->bounds+l.self->needs+__popc(mask&(bit-1));
 l.emit(Load,l.reach(slot));
 if(mode==LayoutSize){l.emit(Push,0,8);l.emit(Num::Shr,U64);}
 if(mode==LayoutAlign){l.emit(Push,0,255);l.emit('&',U64);}
}
// One open field and a fixed part aligned to eight. Every supported
// layout word has alignment at most eight, so the record's alignment
// is known. Round (dynamic bytes + fixed bytes) in packed units.
D __noinline__ U recordExtra(Lower&l,int ty){
 if(l.types.kind(ty)!=Instance)return 0;
 int id=l.nominal(ty);if(id<0)return 0;
 Decl&d=l.d[id];int arg=l.types.a(l.types.b(ty));
 if(d.tag!=Struct||d.generics!=1||!param(arg)||d.views||d.fieldAttributes||(d.flags&CustomLayout))return 0;
 resetLayouts(l);int fuel=LayoutVisits,open=0;U size=0,align=1;
 for(int j=0;j<d.count;j++){
 if(d.types[j]==Param){open++;continue;}
 U part=naturalLayout(l,d.types[j],fuel);
 if(!part||(part>>8)>MaxLayoutBytes-size)return 0;
 size+=part>>8;if((part&255)>align)align=part&255;}
 if(open!=1||align!=8||size>MaxLayoutBytes-7)return 0;
 return size;}
D __noinline__ bool openRecordLayout(Lower&l,int ty,int x,int mode){
 U size=recordExtra(l,ty);
 if(!size)return false;
 if(mode!=LayoutBoth){
 Members&links=l.self->labels;int j=1;
 for(;j<=links[0];j+=3)if(links[j]==-1&&links[j+2]==ty)break;
 if(j>links[0])return false;
 if(mode==LayoutAlign){l.emit(Push,0,8);return true;}}
 int arg=l.types.a(l.types.b(ty));
 layoutWord(l,arg,x,LayoutBoth);
 l.emit(Push,0,(size+7)<<8);l.emit('+',U64);
 l.emit(Push,0,~2047ull);l.emit('&',U64);
 if(mode==LayoutSize){l.emit(Push,0,8);l.emit(Num::Shr,U64);}
 else{l.emit(Push,0,8);l.emit('|',U64);}
 return true;}
D __noinline__ void emitLayout(Lower&l,int ty,int x,int mode){
 if(param(ty)){layoutWord(l,ty,x,mode);return;}
 auto&t=l.types;
 U count=1;
 while(t.kind(ty)==ArrayOf){
 unsigned n=t.b(ty);
 if(n&&count>((~0ull>>8)/n)){l.fail(5,x);return;}
 count*=n;ty=t.a(ty);}
 if(t.kind(ty)==Instance){
 int id=l.nominal(ty);
 if(id>=0&&l.d[id].space==StdSyncSpace&&l.eq(l.d[id].name,"Atomic")){
 ty=t.a(t.b(ty));if(ty!=Bool&&!number(ty)){l.fail(5,x);return;}}}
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
 if(!packed){if(count!=1||!openRecordLayout(l,ty,x,mode))l.fail(5,x);return;}
 size=packed>>8;alignment=packed&255;}
 else{size=bytes;alignment=align;}}
 if(size&&count>MaxLayoutBytes/size){l.fail(5,x);return;}
 size*=count;
 l.emit(Push,0,mode==LayoutSize?size:mode==LayoutAlign?alignment:(size<<8)|alignment);}
// Check each concrete binding through the same calls that will pass
// its layout word. A wrapper adds its fixed fields and rounds to eight.
// Borrow unissued IR for the queue. Revisiting the same binding with the
// same size is harmless. Growing cycles stop at the queue or visit limit.
D __noinline__ bool fitsLayouts(Lower&l,int dest,int slot,U size){
 Op*queue=l.h->ir+l.h->no;
 int cap=l.h->ops-l.h->no;
 if(!cap)return false;
 queue[0]={dest,slot,size};
 int fuel=LayoutVisits;
 for(int i=0,n=1;i<n;i++){
 Op cur=queue[i];Members&links=l.d[cur.op].labels;
 if(links[0]<0)return false;
 for(int j=1;j<=links[0];j+=3){
 int pair=links[j+1];if(pair%MaxFields!=cur.a)continue;
 int id=links[j],k=pair/MaxFields;
 if(id>=0&&!(l.d[id].layouts>>k&1))continue;
 U bytes=cur.val;
 if(int ty=links[j+2]){
 U extra=recordExtra(l,ty);
 if(!extra)return false;
 bytes=(bytes+extra+7)&~7ull;
 if(bytes>MaxLayoutBytes)return false;}
 if(id<0||!(l.d[id].wrappedLayouts>>k&1))continue;
 int q=0;
 while(q<n&&(queue[q].op!=id||queue[q].a!=k||queue[q].val!=bytes))q++;
 if(q==n){if(n>=cap||--fuel<0)return false;queue[n++]={id,k,bytes};}}}
 return true;}
D __noinline__ int layoutArguments(Lower&l,int dest,const int*bound,int x){
 unsigned mask=l.d[dest].layouts;
 for(unsigned bits=mask;bits&&!l.r->error;bits&=bits-1){
 int slot=__ffs(bits)-1,ty=bound[slot],start=l.h->no;
 emitLayout(l,ty,x,LayoutBoth);
 if(l.r->error)break;
 if(l.h->no==start+1&&l.h->ir[start].op==Push){
 if((l.d[dest].wrappedLayouts>>slot&1)&&!fitsLayouts(l,dest,slot,l.h->ir[start].val>>8))l.fail(8,x);}
 else if(!param(ty)||(l.d[dest].wrappedLayouts>>slot&1)){
 // An inferred binding missed by parse must not bypass size validation.
 Members&links=l.self->labels;int j=1;
 int wrapper=param(ty)?0:ty;
 int arg=wrapper?l.types.a(l.types.b(ty)):ty;
 for(;j<=links[0];j+=3)
 if(links[j]==dest&&links[j+1]==slot*MaxFields+arg-Param&&links[j+2]==wrapper)break;
 // Passing the bare parameter on without a recorded edge is safe
 // only if even the largest possible input fits the entire chain.
 if(j>links[0]&&(wrapper||!fitsLayouts(l,dest,slot,MaxLayoutBytes)))l.fail(5,x);}}
 return __popc(mask);}
