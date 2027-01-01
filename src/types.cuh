#pragma once
// Type identity. Scalars and type parameters are small constants, a declared
// struct or enum is Named+index, everything built from other types is an entry
// of a hash-consed table. Equal types always have equal ids, so compare with ==.
// Ids above Composite depend on scheduling: never order, print or store them.
constexpr int MaxFields=16; // type parameters, parameters of a layer or intrinsic
constexpr int MaxPayload=64; // fields of one enum variant, excluding its tag
constexpr int MaxParams=60; // of a function: a bit each in a U, below those views keeps for the result
constexpr int MaxMembers=256; // fields of a struct, variants of an enum: a tag still fits a byte, see Marks
enum {Unit=1,Bool,Byte,U64,I64,Str,Bottom,
 Param=8, // through Param+MaxFields-1: the enclosing declaration's type parameters
 U16=24,U32,I8,I16,I32,F32,F64,RowE,F16=32,Named=33,Open=1<<25,Composite=1<<26};
// RowE appears only inside an error list. It stands for the failures of callback arguments.
// Open + j is the type still to be found of the untyped literal at operation j: see Lower::settle.
D constexpr bool loose(int t){return t>=Open&&t<Composite;}
// The first items, declared by the prelude in compiler.cu.
enum Prelude{IoKindItem,IoErrorItem,MalformedItem,OrderingItem,EqTrait,OrdTrait=6,CloneTrait=9,RangeItem=11,OptionItem,ResultItem,PreludeItems};
enum TypeKind{
 SliceOf=1, // a=element
 ArrayOf,   // a=element, b=length
 TupleOf,   // a=list
 Cons,      // a=type, b=rest. The empty list is 0
 ConsMut,   // the same, for a mut or move parameter of a function type
 ConsMove,
 FnOf,      // a=parameter list, b=result
 Failing,   // a=FnOf, b=list of error types
 Instance,  // a=generic struct or enum (Named+index), b=argument list
 OptionOf,  // a=type
 ResultOf,  // a, b=types
 BufOf,     // a=element. buf<T>, the growable buffer under Vec
 SimdOf,    // a=element, b=lanes (16 or 32)
 BareFnOf}; // a=parameter list, b=result; non-capturing fn(...) type
static_assert(BareFnOf<16);
D constexpr bool integer(int t){return t==Byte||t==U64||t==I64||(t>=U16&&t<=I32);}
D constexpr bool floating(int t){return t==F16||t==F32||t==F64;}
D constexpr bool isSigned(int t){return t==I64||(t>=I8&&t<=I32);}
D constexpr int widthOf(int t){ // bytes of a numeric type
 return t==Byte||t==I8?1:t==U16||t==I16||t==F16?2:t==U32||t==I32||t==F32?4:8;}
// The numeric type spelled by len characters, or 0. str is one too, for convenience.
D int scalarName(const char*z,int len){
 if(len==2&&z[1]=='8')return z[0]=='u'?Byte:z[0]=='i'?I8:0;
 if(len!=3)return 0;
 char c=z[0];int v=(z[1]-'0')*10+z[2]-'0';
 switch(v){
 case 16:return c=='u'?U16:c=='i'?I16:c=='f'?F16:0;
 case 32:return c=='u'?U32:c=='i'?I32:c=='f'?F32:0;
 case 64:return c=='u'?U64:c=='i'?I64:c=='f'?F64:0;}
 return c=='s'&&z[1]=='t'&&z[2]=='r'?Str:0;}
// Open addressing. A used slot never changes, so racing inserts of one type meet
// at the same slot. Key: kind in 6 bits, a and b in 29 bits each.
struct Types{
 U*slot;int mask;
 int kept=0; // the first slots, a power of two, hold the types of the items the server keeps
 D static U key(int kind,int a,int b){return (U)kind<<58|(U)a<<29|(U)b;}
 // Returns 0 when the table is full. Then the compile fails, whatever callers make of the 0, and always with the
 // same error: which worker finds no room depends on the others, but if there is room for all does not.
 D __noinline__ int make(int kind,int a,int b=0){
 if(loose(a))return 0; // only a plain local waits for its type
 U k=key(kind,a,b);unsigned h=(unsigned)((k*0x9E3779B97F4A7C15ull)>>32);
 if(kept){ // mostly the first entry of one of the two tables decides, so both are read at once
 int p=h&(kept-1),q=kept+(h&mask);U x=slot[p],y=slot[q];
 if(x==k)return Composite+p;
 if(!x&&y==k)return Composite+q;}
 for(int n=0;n<kept;n++){
 int p=(h+n)&(kept-1);U old=slot[p];if(old==k)return Composite+p;if(!old)break;}
 for(int n=0;n<=mask;n++){
 if(n==256&&reinterpret_cast<Report*>(slot[-2])->pos==int(slot[-1]))return 0;
 int p=kept+((h+n)&mask);U old=slot[p];
 if(!old)old=atomicCAS(slot+p,0ull,k);
 if(!old||old==k)return Composite+p;}
 // Same reduction as Report::reduce on the shared report at stage zero.
 // Read the header here so the ordinary lookup remains a leaf function.
 Report*dst=reinterpret_cast<Report*>(slot[-2]);
 atomicCAS(&dst->typesFull,0,1);
 atomicCAS(&dst->grid,0ull,Report::launch());
 atomicMin(reinterpret_cast<U*>(&dst->error),(slot[-1]<<32)|8ull);
 return 0;}
 D U at(int ty){return ty>=Composite?slot[ty-Composite]:0;}
 D int kind(int ty){return at(ty)>>58;}
 // One bit for each type: copyable() went through it to its end in this compile. Whether a type is Copy does not
 // depend on who asks, so all functions share them. They lie behind the table, first those of its slots, then
 // those of the declarations. ty is no scalar, parameter or open type.
 D int walk(int ty){return ty>=Composite?ty-Composite:kept+mask+1+ty-Named;}
 D int*walked(int i){return (int*)(slot+kept+mask+1)+(i>>5);}
 D bool isCopy(int ty){int i=walk(ty);return *walked(i)>>(i&31)&1;}
 D void setCopy(int ty){int i=walk(ty);atomicOr(walked(i),1<<(i&31));}
 D int a(int ty){return at(ty)>>29&0x1fffffff;}
 D int b(int ty){return at(ty)&0x1fffffff;}
 D bool isSlice(int ty){return kind(ty)==SliceOf;}
 D bool isArray(int ty){return kind(ty)==ArrayOf;}
 D bool isFn(int ty){int k=kind(ty);return k==FnOf||k==BareFnOf;}
 D bool isClosure(int ty){int k=kind(ty);return k==FnOf||k==Failing;}
 // The element of an array or slice, otherwise 0.
 D int elem(int ty){int k=kind(ty);return k==SliceOf||k==ArrayOf?a(ty):0;}
 D int array(int elem,int len){return elem>0?make(ArrayOf,elem,len):0;}
 D int slice(int elem){return elem>0?make(SliceOf,elem):0;}
 // An array may be passed where a slice of the same element is wanted, and a str where [u8] is.
 D bool accepts(int want,int ty){
 return ty==want||ty==Bottom||(isSlice(want)&&(isArray(ty)?a(want)==a(ty):ty==Str&&a(want)==Byte));}
 // Replaces type parameters by args[]. An unbound parameter stays. Returns 0 when the table is full.
 D __noinline__ int subst(int ty,const int*args,int depth=0){
 if(ty>=Param&&ty<Param+MaxFields)return args[ty-Param]?args[ty-Param]:ty;
 if(ty<Composite||depth>16)return ty;
 int k=kind(ty),x=a(ty),y=b(ty),p=subst(x,args,depth+1),q=(k==ArrayOf||k==SimdOf)?y:subst(y,args,depth+1);
 return p==x&&q==y?ty:(x&&!p)||(y&&!q)?0:make(k,p,q);}
 // Binds parameters of pattern so that it equals ty. False on a mismatch.
 D __noinline__ bool unify(int pattern,int ty,int*args,int depth=0){
 if(pattern>=Param&&pattern<Param+MaxFields){
 if(isClosure(ty))return false;
 int&slot=args[pattern-Param];if(!slot)slot=ty;return accepts(slot,ty);}
 // Identical composite IDs can still contain unbound parameters. A caller
 // and callee use the same parameter numbers, so descend through both parts.
 if(ty==Bottom||(pattern<Composite&&pattern==ty))return true;
 if(pattern<Composite||ty<Composite||depth>16)return false;
 int k=kind(pattern),l=kind(ty);
 if(k==SliceOf&&l==ArrayOf)return unify(a(pattern),a(ty),args,depth+1);
 return k==l&&((k!=ArrayOf&&k!=SimdOf)||b(pattern)==b(ty))&&unify(a(pattern),a(ty),args,depth+1)
 &&(k==ArrayOf||k==SimdOf||unify(b(pattern),b(ty),args,depth+1));}
};
// One composite type needs at least three source bytes; distinct ones are far rarer.
// decls is the number of declarations there is room for.
constexpr int MinTypeSlots=4096;
inline Types reserveTypes(int bytes,int decls,Report*report,int start=0,int kept=0,int minimum=MinTypeSlots){
 static Buffer table;int n=minimum;while(n<bytes/16)n*=2;
 int all=n+(kept+n+decls+63)/64;
 // The report buffer and the request offset are fixed across server requests.
 // Preserve the header along with the retained slots when the table grows.
 static Report*last=nullptr;static int offset=-1;
 Types t{table.grow<U>(2+kept+all,kept?2+kept:0)+2,n-1,kept};
 if(!kept||report!=last||start!=offset){
 U header[]={reinterpret_cast<U>(report),U(start)};
 GPU(cudaMemcpy(t.slot-2,header,sizeof header,cudaMemcpyHostToDevice));
 last=report;offset=start;}
 GPU(cudaMemset(t.slot+kept,0,all*sizeof(U)));return t;}
