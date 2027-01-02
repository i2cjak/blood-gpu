#pragma once
// Calls between Blood and the C code of the request's package. The host has compiled and placed that code, see
// clink.cuh, and the addresses of its functions are in cLinked. Only an operation of an extern service whose C name
// stands there comes here. What signatureC accepts but this cannot pass is refused at the C name.
struct CName{int len;int at;U hash,address;}; // at: where the spelling begins in text. An empty slot has address 0
struct CLinked{const CName*slot;const char*text;unsigned mask;};
static __device__ CLinked cLinked; // slot is null without C code
__host__ __device__ inline U hashC(const char*s,int n){U h=14695981039346656037ull;for(int j=0;j<n;j++)h=(h^(unsigned char)s[j])*1099511628211ull;return h^h>>32;}
D __noinline__ U linkedC(Lower&l,int x){
 const CLinked c=cLinked;if(!c.slot)return 0;
 const Token v=l.t[x];const char*s=l.s+v.pos;U h=hashC(s,v.len);
 for(unsigned p=h;;p++){
 const CName&e=c.slot[p&c.mask];if(!e.address)return 0;
 if(e.hash!=h||e.len!=v.len)continue;
 int j=0;while(j<v.len&&c.text[e.at+j]==s[j])j++;
 if(j==v.len)return e.address;}}
// What travels as one word in a register: 1 for an integer one, 2 for an f64, 3 for an f32, else 0.
D int wordC(int ty){return ty==Bool||integer(ty)?1:ty==F64?2:ty==F32?3:0;}
// The word that C left in a register, whose upper bits mean nothing.
D void wholeC(Lower&l,int ty){if(ty==Bool)l.put(Narrow,Byte);else if(integer(ty)&&widthOf(ty)<8)l.put(Narrow,ty);}
// A record of zeros on the stack, for copyC to fill. Structs, scalars and lists of scalars.
D __noinline__ bool blankC(Lower&l,int ty,int level=0){
 if(wordC(ty)){l.put(Push);return true;}
 if(level>8)return false;
 if(l.types.kind(ty)==ArrayOf){int n=l.types.b(ty);if(n<1||!wordC(l.types.a(ty)))return false;l.put(Push);l.put(Fill,n);return true;}
 int args[MaxFields]={},decl=l.nominal(ty,args);if(decl<0)return false;
 const Decl&e=l.d[decl];if(e.tag!=Struct||!e.count)return false;
 for(int j=0;j<e.count;j++)if(!blankC(l,l.types.subst(e.types[j],args),level+1))return false;
 l.put(Pack,e.count);return true;}
// Replaces the function value on the stack by the address of code with which C can call function dest. It gets a
// frame of its own, so it may run again before it has returned. Every local of it stays in that frame.
D __noinline__ void callbackC(Lower&l,int dest,int x){
 Decl&e=l.d[dest];int ints=0,floats=0;
 bool fine=!e.generics&&!e.fails&&!e.moves&&!e.needs&&(e.ret==Unit||wordC(e.ret));
 for(int j=0;j<e.count&&fine;j++){
 int w=wordC(e.types[j]),align=1;
 if(w>1)floats++;else ints++;
 if(!w)fine=!l.types.isSlice(e.types[j])&&l.sizeC(e.types[j],align)>0&&!(e.views>>j&1);
 else if(e.muts>>j&1)fine=false;}
 if(!fine||ints>6||floats>8){if(!l.r->error)l.fail(5,x);return;}
 l.put(Drop);
 int skip=l.put(Jump),entry=l.put(RtOp,RtCBack,9),first=l.h->nl,old=l.live,record=first+e.count;
 // Argument j as C passed it is local first+j, and record+j what Blood gets.
 ints=floats=0;
 for(int j=0;j<e.count;j++){
 int w=wordC(e.types[j]);
 l.put(RtOp,RtCBack,w>1?(w==2?16:24)+floats++:ints++);
 if(w==1)wholeC(l,e.types[j]);
 l.put(Store,l.hidden(U64));}
 for(int j=0;j<e.count;j++)l.hidden(e.types[j]);
 for(int j=0;j<e.count&&!l.r->error;j++)if(!wordC(e.types[j])){
 if(!blankC(l,e.types[j])){l.fail(5,x);return;}
 l.put(Store,record+j);
 l.copyC(record+j,first+j,e.types[j],0,true,x);}
 if(l.r->error)return;
 for(int j=0;j<l.h->nl-first;j++)l.h->locals[first+j].weight=Pinned;
 for(int j=0;j<e.count;j++)
 if(wordC(e.types[j]))l.put(Load,first+j);else l.put(e.muts>>j&1?LocalAddr:Load,record+j);
 l.put(Invoke,dest,e.count);
 int got=l.hidden(e.ret==Unit?U64:e.ret);l.put(Store,got);
 for(int j=0;j<e.count&&!l.r->error;j++)if(!wordC(e.types[j])&&e.muts>>j&1)l.copyC(record+j,first+j,e.types[j],0,false,x);
 if(l.r->error)return;
 l.live=old;for(int j=first;j<l.h->nl;j++)l.h->locals[j].weight=Pinned;
 l.put(Load,got);l.put(RtOp,RtCBack,10);
 l.h->ir[entry].val=9|U(l.h->nl)<<8;
 l.patch(skip);l.put(CodeAddr,entry);}
// The operation self, as a call of the C function at address, or with address 0 as one of a Blood function of that
// name; false if there is none. x: its C name. Each level passes argument j and, after the call, brings back what C
// wrote there. Not a loop: external() is called only by the kernel, which would set aside the stack for it on every launch.
// passed is one word, since a record would go over that same stack: how many integers, from bit 32 how many floats, and
// from bit 40 a bit for each argument that is a float.
D __noinline__ bool callC(Lower&l,U address,int x,int j=0,U passed=0){
 if(!address)return exportedCall(l,x);
 Decl&f=*l.self;
 if(!j){
 if(!signatureC(l)||f.fails||(f.ret!=Unit&&!wordC(f.ret))){if(!l.r->error)l.fail(5,x);return true;}
 l.put(Push,0,address);}
 int ints=int(passed&255),floats=int(passed>>32&255);
 if(ints>6||floats>8){l.fail(5,x);return true;} // the rest would go on the stack
 if(j==f.count){
 l.put(RtOp,RtCallC,U(ints+floats)|passed>>40<<8|U(1)<<24|U(f.ret==F64?1:f.ret==F32?2:0)<<25);
 if(f.ret==Unit){l.put(Drop);l.put(Push);}else wholeC(l,f.ret);
 return true;}
 int ty=f.types[j],q=f.fields[j]-1,w=wordC(ty),memory=-1,record=-1;bool mut=f.muts>>j&1;
 auto whole=[&]{passed++;};
 // A number that C may write: into memory of its own, or back.
 auto number=[&](bool back){
 CopyC c{__ffs(ty==Bool?1:widthOf(ty))-1,0,1,0,0,0,integer(ty)&&isSigned(ty),back};
 l.put(Load,j);l.put(Push,0,8);l.put('-',U64);l.put(Load,memory);l.put(RtOp,RtCopyC,c.bits());l.put(Drop);};
 if(mut)q--;
 if(l.k(q)==Dots||f.moves>>j&1){l.fail(5,x);return true;}
 int word=mut||w||l.types.isFn(ty)||l.types.isSlice(ty)?-1:l.handleWord(ty);
 if(l.types.isFn(ty)){l.putLoad(j);whole();} // callbackC made it
 else if(w&&!mut){l.putLoad(j);if(w>1)passed+=(1ull<<32)+(1ull<<(40+ints+floats));else whole();}
 else if(l.types.isSlice(ty)){ // pointer and length, or with @ptr the pointer
 int elem=l.types.a(ty);l.putLoad(j);
 if(elem==Byte){ // a slice keeps a word per byte
 memory=l.hidden(U64);l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Push,0,8);l.put('+',U64);
 l.put(Store,memory);l.put(Load,memory);}
 else if(elem==U64||elem==I64||elem==F64)l.put(MemOp,MemBufDataPtr); // the words themselves
 else{l.fail(5,x);return true;}
 whole();
 if(!l.eq(q,"ptr")||l.k(q-1)!='@'){l.putLoad(j);l.put(BufOp,BufLen);whole();}}
 else if(word>=0){l.putLoad(j);l.put(Field,word);whole();}
 else if(w){ // the address of memory of its own
 memory=l.hidden(U64);l.put(Push,0,8);l.put(MemOp,MemAlloc);l.put(Store,memory);
 number(false);l.put(Load,memory);whole();}
 else{
 int align=1,size;
 if(l.types.kind(ty)==OptionOf||l.types.kind(ty)==ArrayOf||(size=l.sizeC(ty,align))<=0){if(!l.r->error)l.fail(5,x);return true;}
 record=l.hidden(ty);l.putLoad(j);l.put(Store,record);
 memory=l.hidden(U64);l.put(Push,0,U((size+7)/8*8));l.put(MemOp,MemAlloc);l.put(Store,memory);
 l.copyC(record,memory,ty,0,false,x);l.put(Load,memory);whole();}
 if(l.r->error)return true;
 callC(l,address,x,j+1,passed);
 // The result of C is on the stack. What follows leaves it there.
 if(l.r->error||!mut||memory<0)return true;
 if(record>=0){l.putLoad(j);l.put(Store,record);l.copyC(record,memory,ty,0,true,x);}
 else if(w)number(true);
 else{l.putLoad(j);l.put(Load,memory);l.put(RtOp,RtBytesBack);l.put(Drop);}
 return true;}
