#pragma once
#include "parse.cuh"
#include "lower_quote.cuh"
// Included by deriver.cu, behind DeriveVm.
// Writes a function of DerivePlan.Emit as tokens, which the parser then reads like any other body. So a quote
// may hold whatever the parser knows. Runs twice: with countOnly it only finds the sizes.
//
// An expression can be thousands of nodes deep, so what is still to write lies on a stack of its own.
struct PlanWriter{
 DeriveVm&vm;
 const Decl&opDecl;
 const Decl&exprDecl;
 const Decl&patDecl;
 const Decl*litDecl;
 U*exprs;U nExprs;
 U*pats;U nPats;
 U*tys;U nTys;const Decl*tyDecl; // the plan's types
 bool countOnly;
 int strCur,tokCur;
 bool err=false;
 // Of a function that is no operation of the trait: its std.meta.ParamSig values. Their names are written before the body.
 const U*params=nullptr;const Decl*paramDecl=nullptr;

 enum Kind{Text_,Expression,Statements,Pattern,TypeOf,Name,Each,Template};
 // How an expression stands: alone between brackets and commas, as an operand, or as a statement.
 enum Mode{Free,Operand,Statement};
 struct Item{short kind,mode;int n;U a,b;};
 static constexpr int MaxItems=8192,MaxOpen=512,MaxTokens=1<<17;
 Item*items=nullptr;int*open=nullptr;
 int nItems=0,nOpen=0,gap=0,first=0;
 // A chain of conditions this long is written flat, see writeStmts. flats: the braces of the loops made for that.
 static constexpr int FlatFrom=20,MaxFlats=16;
 int flats[MaxFlats],nFlats=0;

 D int no(const char*why){if(!err){err=true;if(!vm.failed)vm.trapMsg(5,why);}return 0;}
 D int malformed(){return no("emitted a malformed plan");}
 // Names the kind that is missing.
 D __noinline__ int unknownKind(int nameTok){
  char why[96];int at=0;
  msgPutStr(why,at,64,"emitted an unsupported node: ");
  const Token&t=vm.g.t[nameTok];
  msgPut(why,at,95,vm.g.s+t.pos,t.len);
  why[at]=0;
  return no(why);}

 // ---- Tokens
 // gap: 0 right behind the token before, 1 a space, 2 a new line.
 D __noinline__ int token(int kind,const char*src,int len,int mate=-1,int space=1){
  if(err)return 0;
  if(tokCur-first>=MaxTokens){err=true;vm.trapMsg(8,"exceeded expression limit",MaxTokens);return 0;}
  if(gap>space)space=gap;
  gap=0;
  int id=tokCur++;
  if(!countOnly){
   char*z=(char*)vm.g.s+strCur;
   if(space)z[0]=space==2?'\n':' ';
   for(int k=0;k<len;k++)z[(space>0)+k]=src[k];
   ((Token*)vm.g.t)[id]={strCur+(space>0),len,kind,mate};}
  strCur+=(space>0)+len;
  if(kind=='('||kind=='['||kind=='{'||kind==Hole){
   if(nOpen==MaxOpen){err=true;vm.trapMsg(8,"exceeded expression recursion limit",MaxOpen);return 0;}
   open[nOpen++]=id;}
  else if(kind==')'||kind==']'||kind=='}'){
   if(!nOpen)return malformed();
   int o=open[--nOpen];
   if(!countOnly){((Token*)vm.g.t)[o].mate=id;((Token*)vm.g.t)[id].mate=o;}}
  return id;}
 D static bool digit(char c){return c>='0'&&c<='9';}
 D static bool wordy(char c){return digit(c)||(c>='a'&&c<='z')||(c>='A'&&c<='Z')||c=='_';}
 D void word(const char*z,int len,int space=1){
  int mate=-1;
  if(len&&digit(z[0])){token('0',z,len,-1,space);return;} // the place in a tuple
  if(len<=keyword::Longest)mate=-1-keyword::number(keyword::pack(z,len),len,len==9?z[8]:0);
  token('a',z,len,mate,space);}
 // A few tokens of source text. Here only what this file writes.
 D __noinline__ void put(const char*z){
  for(int space=0;*z;space=0){
   if(*z=='\n'){gap=2;z++;continue;}
   if(*z==' '){space=1;z++;if(!*z)return;}
   if(*z=='\n')continue;
   int len=1;
   if(wordy(*z)){while(wordy(z[len]))len++;word(z,len,space);z+=len;continue;}
   char c=z[0],n=z[1];int kind=(unsigned char)c;
   if(c=='.'&&n=='.')kind=Range;
   else if(c=='='&&n=='=')kind=Eq;
   else if(c=='!'&&n=='=')kind=Ne;
   else if(c=='<'&&n=='=')kind=Le;
   else if(c=='&'&&n=='&')kind=And;
   else if(c=='|'&&n=='|')kind=Or;
   if(kind>=256)len=2;
   token(kind,z,len,-1,space);z+=len;}}
 D void number(U v,const char*suffix=""){
  char text[28];int at=20,end=20;
  do{text[--at]=char('0'+v%10);v/=10;}while(v);
  while(*suffix)text[end++]=*suffix++;
  token('0',text+at,end-at);}
 D void integer(long long v,const char*suffix){
  if(v<0)put(" -");
  number(v<0?0-U(v):U(v),suffix);}
 D void name(U str,int space=1){
  if(!(str=vm.textAt(unknown(str)?0:str))||!*(const U*)str){malformed();return;}
  word((const char*)str+8,int(*(const U*)str),space);}
 // Text with mate 1 is raw.
 D void quotes(U str){
  if(!(str=vm.textAt(unknown(str)?0:str))){malformed();return;}
  token('"',"\"",1);
  if(U n=*(const U*)str)token(Text,(const char*)str+8,int(n),1,0);
  token('"',"\"",1,-1,0);}
 D void declared(int j,int space=1){
  const Decl&d=vm.g.d[j];const Token&t=vm.g.t[d.member?d.member:d.name];
  token('a',vm.g.s+t.pos,t.len,DeclToken-j,space);}
 D void type(int ty,int space=1){if(ty)token('a',"type",4,TypeToken-ty,space);}

 // ---- What a deriver hands over
 D static U enumTag(const DeriveVm&vm,const Decl&e,U v){return !e.arity?v:vm.held(v,2)?((const U*)v)[1]:~0ull;}
 // The record at v, or null with an error when it or a word of it is unknown.
 D const U*rec(U v){
  const U*n=(const U*)v;
  if(unknown(v)){err=true;vm.trapUnknown(v);return nullptr;}
  if(!vm.record(v)||!n[0]){malformed();return nullptr;}
  for(U k=1;k<=n[0];k++)if(unknown(n[k])){err=true;vm.trapUnknown(n[k]);return nullptr;}
  return n;}
 // Whether the node n says it is a variant of e and has all its parts.
 D static bool whole(const Decl&e,const U*n){return n[1]<U(e.count)&&n[0]>U(e.width(int(n[1])));}
 // A node of an enum with payloads, or null with an error.
 D const U*node(const Decl&e,U v){const U*n=rec(v);if(n&&!whole(e,n)){malformed();n=nullptr;}return n;}
 D U unwrapId(U handle)const{
  // Expr/Pat/Def handle may be a 1-field struct [1, id] or direct u64.
  U id=unknown(handle)?~0ull:vm.held(handle,2)?((const U*)handle)[1]:handle;
  return unknown(id)?~0ull:id;} // ~0 is past every list
 // The part lbl of a node. Not having it is an error.
 D U part(const Decl&e,const U*n,const char*lbl){
  int tag=int(n[1]),at=vm.partOf(e,tag,lbl);
  if(at<0){malformed();return DeriveUnknown;}
  return n[2+at-e.types[tag]];}
 D bool has(const Decl&e,const U*n,const char*lbl){return vm.partOf(e,int(n[1]),lbl)>=0;}
 // The same for a struct.
 D U field(const Decl&d,const U*n,const char*lbl){
  int at=vm.findField(d,lbl);
  if(at<0||n[0]!=U(d.count)){malformed();return DeriveUnknown;}
  return n[1+at];}
 // The buffer header of the list a node holds under lbl, or null with an error.
 D const U*list(const Decl&e,const U*n,const char*lbl){
  int tag=int(n[1]),at=vm.partOf(e,tag,lbl);
  const U*h=at<0?nullptr:(const U*)vm.unwrapVec(e.params[at],n[2+at-e.types[tag]]);
  if(vm.failed)err=true;
  if(!h)malformed();
  return h;}
 // Of such a list, the struct its items are.
 D int itemDecl(const Decl&e,const U*n,const char*lbl){int at=vm.partOf(e,int(n[1]),lbl);return at<0?-1:vm.vecElemNominal(e.params[at]);}
 // An Option. True with v set when there is something.
 D bool given(U o,U&v){
  const U*n=rec(o);if(!n)return false;
  if(n[0]>1)v=n[2];
  return n[0]>1;}
 // The declaration a Def means, or -1 with an error.
 D int declAt(U handle){
  U id=unwrapId(handle);
  if(id==QuoteOptionId)return OptionItem;
  const U*h=vm.header(vm.defKeys);
  if(!h||id>=h[1]){no("named a definition outside of its schema");return -1;}
  return int(((const U*)h[0])[id]);}
 // Whether it means the rule of a refined type: a value of its base keeps it if T.check(value).is_some().
 D bool isRule(U handle)const{
  U id=unwrapId(handle);const U*h=vm.header(vm.defKeys);
  return h&&id<h[1]&&((const U*)h[0])[id]&HoldsKey;}
 // The variant name of an operator, a convention or the like: the token, or 0 with an error.
 D int choice(const Decl&e,const U*n,const char*lbl){
  int at=vm.partOf(e,int(n[1]),lbl);
  return at<0?malformed():chosen(e.params[at],n[2+at-e.types[int(n[1])]]);}
 D int chosen(int ty,U v){
  int e=vm.unwrapNominal(ty);
  U tag=e>=0&&vm.g.d[e].tag==Enum?enumTag(vm,vm.g.d[e],v):~0ull;
  return tag<U(e>=0?vm.g.d[e].count:0)?vm.g.d[e].fields[tag]:malformed();}
 // The type an entry of the plan's types writes, or 0 with an error.
 D __noinline__ int emitTy(U handle,int depth=0){
  U id=unwrapId(handle);
  if(id>=nTys||!tyDecl)return no("used a type outside of its plan");
  if(depth>8)return no("wrote a type that is nested too deep");
  const U*n=node(*tyDecl,tys[id]);if(!n)return 0;
  int tag=int(n[1]),x=tyDecl->fields[tag];
  Types&types=vm.g.types;
  auto listed=[&](const char*lbl){ // a type list, or -1 with an error
   const U*h=list(*tyDecl,n,lbl);
   int l=0;
   for(U k=h?h[1]:0;k-->0&&!err;){int ty=emitTy(((const U*)h[0])[k],depth+1);l=ty?types.make(Cons,ty,l):0;if(!l)err=true;}
   return err?-1:l;};
  if(vm.g.eq(x,"Unit"))return Unit;
  if(vm.g.eq(x,"Bool"))return Bool;
  if(vm.g.eq(x,"Str"))return Str;
  if(vm.g.eq(x,"SelfType"))return opDecl.owner>=0?vm.g.d[opDecl.owner].types[0]:0;
  if(vm.g.eq(x,"Slice")||vm.g.eq(x,"Buf")||vm.g.eq(x,"Array")){
   int el=emitTy(part(*tyDecl,n,"elem"),depth+1);if(!el)return 0;
   return vm.g.eq(x,"Array")?types.array(el,int(part(*tyDecl,n,"len"))):types.make(vm.g.eq(x,"Buf")?BufOf:SliceOf,el);}
  if(vm.g.eq(x,"Tuple")){int l=listed("items");return l<0?0:l?types.make(TupleOf,l):Unit;}
  if(vm.g.eq(x,"Named")){
   int j=declAt(part(*tyDecl,n,"def")),l=err?-1:listed("args");
   if(l<0)return 0;
   if(j==OptionItem&&l)return types.make(OptionOf,types.a(l));
   if(j==ResultItem&&l&&types.b(l))return types.make(ResultOf,types.a(l),types.a(types.b(l)));
   int z=0;for(int q=l;q;q=types.b(q))z++;
   if(z!=vm.g.d[j].generics)return no("emitted a malformed type");
   return l?types.make(Instance,Named+j,l):Named+j;}
  const bool simd=vm.g.eq(x,"Simd");
  if(simd||(vm.g.eq(x,"Scalar")&&tyDecl->width(tag)==1)){
   int c=choice(*tyDecl,n,simd?"lane":"kind");if(!c)return 0;
   const Token&t=vm.g.t[c];
   const char*z=vm.g.s+t.pos;
   char low[3]={char(z[0]|32),t.len>1?z[1]:'0',t.len>2?z[2]:'0'};
   int ty=vm.g.eq(c,"Bool")?Bool:t.len<4&&(z[0]=='U'||z[0]=='I'||z[0]=='F')?scalarName(low,t.len):0;
   if(ty&&ty!=Str){
    if(!simd)return ty;
    U lanes=part(*tyDecl,n,"width");if(err)return 0;
    return lanes<2||lanes>64||lanes&(lanes-1)?no("emitted a malformed type"):types.make(SimdOf,ty,int(lanes));}}
  return unknownKind(x);}

 // ---- What is still to write. The last thing pushed is written first.
 D void push(Item i){
  if(nItems==MaxItems){if(!err){err=true;vm.trapMsg(8,"exceeded expression recursion limit",MaxItems);}return;}
  items[nItems++]=i;}
 D void later(const char*z){push({Text_,0,0,U(z),0});}
 D void expr(U h,int mode=Free){push({Expression,short(mode),0,h,0});}
 D void stmts(U h,bool flat=false){push({Statements,short(flat),0,h,0});}
 D void block(U h){later(" }");stmts(h);later(" {");}
 D void pat(U h){push({Pattern,0,0,h,0});}
 D void typeOf(U h){push({TypeOf,0,0,h,0});}
 D void named(U str,bool tight=false){push({Name,0,tight,str,0});}
 // The items of a list. what is a SpliceKind.
 D void each(const U*h,int what,int decl,bool lines=false){if(h)push({Each,short(what|(lines?64:0)),decl,U(h),0});}

 D void typeArgs(const Decl&e,const U*n){
  const U*h=has(e,n,"type_args")?list(e,n,"type_args"):nullptr;
  if(h&&h[1]){later(">");each(h,SpliceTy,0);later("<");}}
 D void init(const Decl&d,U v){const U*n=rec(v);if(n){expr(field(d,n,"value"));later(":");named(field(d,n,"name"));}}
 // Whether the items of a record are numbered, as those of a tuple variant are.
 D bool numbered(const Decl&d,const U*h){
  if(!h||!h[1])return false;
  const U*n=rec(*(const U*)h[0]);if(!n)return false;
  U s=vm.textAt(field(d,n,"name"));
  return s&&*(const U*)s&&digit(((const char*)s)[8]);}
 D void values(const Decl&e,const U*n){
  int at=itemDecl(e,n,"fields");const U*h=list(e,n,"fields");
  if(!h||!h[1])return;
  if(at<0){malformed();return;}
  // Values of a tuple variant go by their place.
  if(numbered(vm.g.d[at],h)){later(" )");each(h,SpliceInit,~at);later("(");}
  else{later(" }");each(h,SpliceInit,at);later(" {");}}
 D void oneArm(const Decl&d,U v){
  const U*n=rec(v);if(!n)return;
  expr(field(d,n,"body"));later(" =>");
  if(vm.findField(d,"has_guard")>=0&&field(d,n,"has_guard")){expr(field(d,n,"guard"));later(" if");}
  pat(field(d,n,"pat"));later("\n");}
 D void oneArg(const Decl&d,U v){
  const U*n=rec(v);if(!n)return;
  int at=vm.findField(d,"convention"),c=at<0?malformed():chosen(d.types[at],n[1+at]);if(!c)return;
  bool read=vm.g.eq(c,"Read");
  expr(field(d,n,"value"),read?Free:Operand);
  if(!read)later(vm.g.eq(c,"Inout")?" mut":" move");}
 D void oneStep(const Decl&e,U v){
  const U*n=node(e,v);if(!n)return;
  if(!vm.g.eq(e.fields[int(n[1])],"Let")){expr(part(e,n,"expr"),Statement);return;}
  expr(part(e,n,"value"));later(" =");typeOf(part(e,n,"ty"));later(":");named(part(e,n,"name"));later(" let");}
 D void oneField(const Decl&d,U v,bool plain){
  const U*n=rec(v);if(!n)return;
  pat(field(d,n,"pat"));
  if(!plain){later(":");named(field(d,n,"name"));}}
 D __noinline__ void next(Item i){
  const U*h=(const U*)i.a;
  if(i.b+(i.mode>>7&1)>=h[1])return; // 128: all but the last
  U v=((const U*)h[0])[i.b];
  int what=i.mode&63;
  if(i.b)put(i.mode&64?"\n":",");
  i.b++;push(i);
  const Decl*d=i.n>=0?&vm.g.d[i.n]:&vm.g.d[~i.n];
  switch(what){
  case SpliceExpr:expr(v,i.mode&64?Statement:Free);break;
  case SplicePat:pat(v);break;
  case SpliceTy:typeOf(v);break;
  case SpliceDef:{int j=declAt(v);if(!err)declared(j);break;}
  case SpliceArm:oneArm(*d,v);break;
  case SpliceInit:if(i.n>=0)init(*d,v);else if(const U*n=rec(v))expr(field(*d,n,"value"));break;
  case SpliceArg:oneArg(*d,v);break;
  case SpliceStep:oneStep(*d,v);break;
  case SplicePatField:oneField(*d,v,i.n<0);break;
  case SpliceItem:{
   const U*n=node(*d,v);if(!n)break;
   int x=d->fields[int(n[1])];
   if(!vm.g.eq(x,"Value")){unknownKind(x);break;}
   expr(part(*d,n,"expr"));break;}}}

 // ---- Patterns
 D __noinline__ void literalOf(const Decl&e,U v){
  const U*n=node(e,v);if(!n)return;
  int x=e.fields[int(n[1])];
  auto is=[&](const char*z){return vm.g.eq(x,z);};
  if(is("Unit")){put(" ()");return;}
  if(is("Int")){
   U hi=part(e,n,"high"),lo=part(e,n,"low");
   if(!hi)number(lo);else if(hi==~0ull&&lo){put(" -");number(0-lo);}else no("wrote a number that is not supported");
   return;}
  if(is("Str")){quotes(part(e,n,"value"));return;}
  if(is("Char")){token('0',"'c'",3,int(part(e,n,"code")));return;}
  if(is("F32")||is("F64")||is("Float")){
   // Whole numbers alone have a short text that is exact.
   U bits=part(e,n,"bits");bool f=is("F32");
   if(n[0]==3){ // what the source has, see floatAt
    const Token t=vm.g.t[int(n[3])];
    if(bits>>63)put(" -");
    token('0',vm.g.s+t.pos,t.len);return;}
   int width=f?23:52,ex=int(bits>>width)&(f?255:2047),bias=f?127:1023;
   U m=(bits&((1ull<<width)-1))|(ex?1ull<<width:0);int down=bias+width-ex;
   if(bits&&(down<0||down>width||m&((1ull<<down)-1))){unknownKind(x);return;}
   if(bits>>(f?31:63)){put(" -");}
   number(bits?m>>down:0,f?".0f32":is("F64")?".0f64":".0");return;}
  static constexpr const char*names[]={"U8","U16","U32","U64","I8","I16","I32","I64"},*ends[]={"u8","u16","u32","u64","i8","i16","i32","i64"};
  if(is("Bool")){put(part(e,n,"value")?" true":" false");return;}
  for(int k=0;k<8;k++)if(is(names[k])){
   U w=part(e,n,"value");
   if(k<4)number(w,ends[k]);
   // The least number has no positive one to negate, so it is left as it is written in Blood.
   else integer((long long)w,ends[k]);
   return;}
  unknownKind(x);}
 D __noinline__ void writePat(U handle){
  U id=unwrapId(handle);
  if(id>=nPats){malformed();return;}
  const Decl&e=patDecl;
  const U*n=node(e,pats[id]);if(!n)return;
  int tag=int(n[1]),x=e.fields[tag];
  auto is=[&](const char*z){return vm.g.eq(x,z);};
  if(is("Wild")||is("Wildcard")){put(" _");return;}
  if(is("Bind")||is("Bare")){name(part(e,n,"name"));return;}
  if(is("Bool")){put(part(e,n,"value")?" true":" false");return;}
  if(is("U64")){number(n[2]);return;}
  if(is("I64")){integer((long long)part(e,n,"value"),"");return;}
  if(is("Str")){quotes(part(e,n,"value"));return;}
  if(is("Lit")&&litDecl){literalOf(*litDecl,part(e,n,"lit"));return;}
  if(is("Const")){int j=declAt(part(e,n,"ty"));if(!err)declared(j);return;}
  if(is("Tuple")){const U*h=list(e,n,"items");if(!h)return;later(h[1]==1?",)":" )");each(h,SplicePat,0);put(" (");return;}
  if(is("Or")){
   const U*h=list(e,n,"alts");if(!h)return;
   for(U k=h[1];k-->0&&!err;){pat(((const U*)h[0])[k]);if(k)later(" |");}
   return;}
  if(is("Variant")||is("Struct")){
   bool one=is("Variant");
   int j=declAt(n[2]),at=itemDecl(e,n,"fields");const U*h=list(e,n,"fields");
   if(err)return;
   if(at<0){malformed();return;}
   const Decl&d=vm.g.d[j];
   int w=d.count,plain=0;
   if(one){
    U s=part(e,n,"variant");int v=0;
    while(v<d.count&&!vm.strEqTok(s,d.fields[v]))v++;
    if(d.tag!=Enum||v==d.count){malformed();return;}
    w=d.width(v);plain=w&&!d.labels[d.types[v]];
    declared(j);put(".");name(s,0);
    if(!w)return;}
   else declared(j);
   if(plain&&h[1]){
    // By position, so each has to stand at its own.
    if(h[1]!=U(w)){no("bound some fields of a tuple variant, which is not supported");return;}
    for(U k=0;k<h[1];k++){
     const U*f=rec(((const U*)h[0])[k]);if(!f)return;
     U s=vm.textAt(field(vm.g.d[at],f,"name")),len=s?*(const U*)s:0;const char*z=(const char*)s+8;
     if(!(len==1?U(z[0]-'0')==k:len==2&&U((z[0]-'0')*10+z[1]-'0')==k)){no("bound fields of a tuple variant out of order, which is not supported");return;}}
    put("(");later(" )");each(h,SplicePatField,~at);return;}
   put(" {");later(h[1]<U(w)?h[1]?", .. }":" .. }":" }");each(h,SplicePatField,at);return;}
  unknownKind(x);}

 // ---- Expressions
 // Past what only marks a place in the source.
 D const U*reach(U handle){
  U id=unwrapId(handle);
  for(int k=0;k<64;k++){
   if(id>=nExprs){malformed();return nullptr;}
   const U*n=rec(exprs[id]);if(!n)return nullptr;
   if(n[1]==QuoteTokens&&n[0]>=3)return n;
   if(!whole(exprDecl,n)){malformed();return nullptr;}
   int x=exprDecl.fields[int(n[1])];
   if(vm.g.eq(x,"Quoted")){id=unwrapId(part(exprDecl,n,"expr"));continue;}
   if(vm.g.eq(x,"QuoteRead")){id=unwrapId(part(exprDecl,n,"slot"));continue;}
   if(vm.g.eq(x,"Region")){id=unwrapId(part(exprDecl,n,"body"));continue;}
   return n;}
  malformed();return nullptr;}
 D bool isKind(const U*n,const char*z){return n[1]!=QuoteTokens&&vm.g.eq(exprDecl.fields[int(n[1])],z);}
 // Whether the text of n is one operand as it stands. A record is not: in the head of an if it needs brackets.
 D __noinline__ bool atomic(const U*n){
  if(n[1]!=QuoteTokens){
   static constexpr const char*one[]={"Unit","Bool","Uint","LitU64","Str","Param","Local","Def","Field","Index","Call","Tuple","List","Propagate","CallClosure","Buffer"};
   for(const char*z:one)if(vm.g.eq(exprDecl.fields[int(n[1])],z))return true;
   return false;}
  Job&g=vm.g;int q=int(n[3]),end=g.t[q].mate,angle=0;
  if(q+1==end)return true;
  for(q++;q<end;q++){
   int c=g.k(q);
   if(c=='$'){if(g.k(q+1)=='(')q=g.t[q+1].mate;else q++;continue;}
   if(c=='('||c=='['){if(g.line(q)&&q>int(n[3])+1)return false;q=g.t[q].mate;continue;}
   if(c=='a'&&g.word(q)&&g.word(q)!=W("std")&&g.word(q)!=W("true")&&g.word(q)!=W("false"))return false;
   if(c=='<'&&g.k(q-1)==':'){angle++;continue;}
   if(c=='>'&&angle){angle--;continue;}
   if(c!='a'&&c!='.'&&c!='0'&&c!=':'&&c!='?'&&c!='"'&&c!=Text)return false;}
  return true;}
 // Whether a quote is more than one statement, or declares something.
 D bool several(const U*n){
  Job&g=vm.g;int q=int(n[3]),end=g.t[q].mate;
  for(q++;q<end;q++){
   int w=g.word(q);
   if(g.k(q)==';'||w==W("let")||w==W("defer")||w==W("errdefer")||(g.k(q)==Range&&g.k(q+1)=='$'))return true;
   if(g.line(q)&&q>int(n[3])+1&&g.k(q)!='.')return true;
   if(g.k(q)=='('||g.k(q)=='['||g.k(q)=='{')q=g.t[q].mate;}
  return false;}
 // Where the block of a quote `if C { ..; $rest }` opens, or 0. What comes before $rest may be missing, and
 // `else { () }` may follow.
 D __noinline__ int restOf(const U*n){
  if(n[1]!=QuoteTokens||!(n[0]&1)||n[0]<5||n[n[0]-1]!=SpliceExpr)return 0;
  Job&g=vm.g;int q=int(n[3])+1,end=g.t[q-1].mate;
  if(g.word(q)!=W("if"))return 0;
  for(q++;q<end&&g.k(q)!='{';q++)if(g.k(q)=='('||g.k(q)=='[')q=g.t[q].mate;
  if(q>=end)return 0;
  int m=g.t[q].mate;
  return (m+1==end||(m+6==end&&g.word(m+1)==W("else")&&g.k(m+2)=='{'&&g.k(m+3)=='('&&g.k(m+4)==')'))&&
   g.k(m-1)=='a'&&g.k(m-2)=='$'&&(g.k(m-3)==';'||m-3==q)?q:0;}
 // Whether the quote is statements and then `; $rest`.
 D bool restLast(const U*n){
  if(n[1]!=QuoteTokens||!(n[0]&1)||n[0]<5||n[n[0]-1]!=SpliceExpr)return false;
  Job&g=vm.g;int end=g.t[int(n[3])].mate;
  return end-4>int(n[3])&&g.k(end-1)=='a'&&g.k(end-2)=='$'&&g.k(end-3)==';';}
 // The same for nodes, which short quotes become. What an `if` without more than `else { () }` does, or 0.
 D __noinline__ U ifOnly(const U*n){
  if(!isKind(n,"If"))return 0;
  const U*o=reach(part(exprDecl,n,"else_branch"));
  return o&&isKind(o,"Unit")?part(exprDecl,n,"then_branch"):0;}
 // And the last statement of a block with more than one, or 0.
 D __noinline__ U lastOf(const U*n){
  if(!isKind(n,"Block"))return 0;
  const U*h=list(exprDecl,n,"stmts");if(!h)return 0;
  if(part(exprDecl,n,"has_tail"))return h[1]?part(exprDecl,n,"tail"):0;
  if(h[1]<2)return 0;
  const U v=((const U*)h[0])[h[1]-1];
  return unknown(v)?0:v;}
 // Whether FlatFrom such quotes stand in each other's rest from handle on.
 D __noinline__ bool longChain(U handle){
  int count=0;
  for(int k=0;k<8*FlatFrom&&count<FlatFrom;k++){
   const U*n=reach(handle);if(!n)return false;
   U rest;
   if(restOf(n)){count++;handle=n[n[0]];}
   else if(restLast(n))handle=n[n[0]];
   else if((rest=ifOnly(n))){count++;handle=rest;}
   else if((rest=lastOf(n)))handle=rest;
   else if(isKind(n,"Let")||isKind(n,"QuoteLet"))handle=part(exprDecl,n,"body");
   else return false;}
  return count==FlatFrom;}
 // Whether v is nothing but an if with its branches, which can stand behind an else without braces.
 D __noinline__ bool chained(U v){
  const U*n=reach(v);if(!n)return false;
  if(n[1]!=QuoteTokens)return isKind(n,"If");
  Job&g=vm.g;int q=int(n[3])+1,end=g.t[q-1].mate;
  while(g.word(q)==W("if")){
   for(q++;q<end&&g.k(q)!='{';q++)if(g.k(q)=='('||g.k(q)=='[')q=g.t[q].mate;
   if(q>=end)return false;
   q=g.t[q].mate+1;
   if(q==end)return true;
   if(g.word(q)!=W("else"))return false;
   if(g.k(++q)=='{')return g.t[q].mate+1==end;}
  return false;}
 // Token id, a break or continue that the deriver wrote, must not mean a loop of flats.
 D __noinline__ void leaves(int id){
  if(countOnly||!nFlats||err)return;
  Job&g=vm.g;
  auto closes=[&](int z){int k=g.k(z);return k==')'||k==']'||k=='}';};
  for(int z=id-1;z>first;z--){
   if(closes(z)){z=g.t[z].mate;continue;}
   if(g.k(z)!='{')continue;
   for(int k=0;k<nFlats;k++)if(flats[k]==z){no("leaves a loop from inside a long chain of conditions, which is not supported");return;}
   for(int y=z-1;y>first;y--){
    if(closes(y)){y=g.t[y].mate;continue;}
    int w=g.word(y),k=g.k(y);
    if(w==W("loop")||w==W("for")||w==W("while"))return;
    if(k=='{'||k=='('||k=='['||k==';'||g.line(y))break;}}}
 // As what a block holds, so without braces of its own. With flat in a loop that is left where a condition fails:
 // if A { a; if B { b } else { () } } else { () } is loop { if !(A) { break }; a; if !(B) { break }; b; break }. Each
 // pass over the code recurses into blocks, and a record of a hundred fields would need more stack than there is.
 D __noinline__ void writeStmts(U handle,bool flat=false){
  const U*n=reach(handle);if(!n)return;
  const Decl&e=exprDecl;
  const int o=restOf(n);
  const U then=o?0:ifOnly(n),last=o||then?0:lastOf(n);
  if(!flat&&(o||then)&&nFlats<MaxFlats&&longChain(handle)){
   put("\n loop {");flats[nFlats++]=tokCur-1;later(" }");stmts(handle,true);return;}
  if(flat&&o){
   Job&g=vm.g;int start=int(n[3]),at=0;
   for(int z=start+1;z<o;z++)if(g.k(z)=='$'){at++;if(g.k(z+1)=='(')z=g.t[z+1].mate;}
   stmts(n[n[0]],true);
   push({Template,Statement,g.t[o].mate-2,U(n),U(o+1)<<32|unsigned(at)});
   later("\n");later(" ) { break }");
   push({Template,Free,o,U(n),U(start+2)<<32});
   put("\n if !(");return;}
  if(flat&&restLast(n)){
   int start=int(n[3]);
   stmts(n[n[0]],true);push({Template,Statement,vm.g.t[start].mate-2,U(n),U(start+1)<<32});
   put("\n");return;}
  if(flat&&then){stmts(then,true);later("\n");later(" ) { break }");expr(part(e,n,"cond"));put("\n if !(");return;}
  if(flat&&!last&&!isKind(n,"Let")&&!isKind(n,"QuoteLet")){later("\n break");flat=false;}
  put("\n");
  if(n[1]==QuoteTokens){push({Template,Statement,0,U(n),U(n[3]+1)<<32});return;}
  if(isKind(n,"Let")||isKind(n,"QuoteLet")||isKind(n,"Destructure")){
   stmts(part(e,n,"body"),flat);later("\n");
   if(isKind(n,"Destructure")){U other=0;if(given(part(e,n,"else_body"),other)){block(other);later(" else");}}
   expr(part(e,n,"value"));later(" =");
   if(has(e,n,"ty")){typeOf(part(e,n,"ty"));later(":");}
   if(isKind(n,"Let"))named(part(e,n,"name"));
   else if(isKind(n,"QuoteLet"))expr(part(e,n,"slot"));
   else pat(part(e,n,"pattern"));
   put(" let");return;}
  if(isKind(n,"Defer")||isKind(n,"Errdefer")){
   stmts(part(e,n,"body"));later("\n");expr(part(e,n,"action"),Statement);
   put(isKind(n,"Defer")?" defer":" errdefer");return;}
  if(isKind(n,"Block")){
   const U*h=list(e,n,"stmts");if(!h)return;
   bool tail=part(e,n,"has_tail");
   if(last&&(flat||longChain(last))){
    stmts(last,flat);later("\n");
    push({Each,short(SpliceExpr|64|(tail?0:128)),0,U(h),0});
    return;}
   if(tail){stmts(part(e,n,"tail"));later("\n");}
   else if(!h[1]){put(" ()");return;}
   each(h,SpliceExpr,0,true);return;}
  writeExpr(handle,Statement);}
 D __noinline__ void writeExpr(U handle,int mode){
  const U*n=reach(handle);if(!n)return;
  const Decl&e=exprDecl;
  bool sole=atomic(n);
  if(n[1]==QuoteTokens){
   if(!sole&&several(n)){put(" {");later(" }");stmts(handle);return;}
   if(!sole&&mode==Operand){put(" (");later(" )");mode=Free;}
   // A statement of its own keeps what it declares to itself, so only writeStmts says Statement.
   push({Template,short(mode==Operand?Operand:Free),0,U(n),U(n[3]+1)<<32});return;}
  if(!sole&&mode==Operand){put(" (");later(" )");}
  int x=e.fields[int(n[1])];
  auto is=[&](const char*z){return vm.g.eq(x,z);};
  auto at=[&](const char*z){return part(e,n,z);};
  if(is("Lit")){if(litDecl)literalOf(*litDecl,at("lit"));else malformed();return;}
  if(is("Unit")){put(" ()");return;}
  if(is("Bool")){put(at("value")?" true":" false");return;}
  // A bare integer takes its type from where it stands, like one in the source.
  if(is("Uint")){number(n[2]);return;}
  if(is("LitU64")){number(n[2],"u64");return;}
  if(is("Int")){integer((long long)n[2],"");return;}
  if(is("LitI64")){integer((long long)n[2],"i64");return;}
  if(is("Str")){quotes(at("value"));return;}
  if(is("Local")){name(at("name"));return;}
  if(is("Param")){
   if(n[2]>=U(opDecl.count)){malformed();return;}
   if(params){if(const U*q=rec(params[n[2]]))name(field(*paramDecl,q,"name"));return;}
   const Token&t=vm.g.t[opDecl.fields[int(n[2])]];word(vm.g.s+t.pos,t.len);return;}
  if(is("Def")){int j=declAt(at("target"));if(err)return;declared(j);typeArgs(e,n);return;}
  if(is("Let")||is("QuoteLet")||is("Destructure")||is("Defer")||is("Errdefer")||is("Block")){put(" {");later(" }");stmts(handle);return;}
  if(is("If")){
   // One chain of else if costs the parser no depth.
   const U*o=reach(at("else_branch"));if(!o)return;
   if(o[1]!=QuoteTokens&&isKind(o,"If")){expr(at("else_branch"),Free);later(" else");}
   else{block(at("else_branch"));later(" else");}
   block(at("then_branch"));later(" )");expr(at("cond"));put(" if (");return;}
  if(is("Match")||is("Try")){
   bool match=is("Match");
   const U*h=list(e,n,"arms");int d=itemDecl(e,n,"arms");if(!h)return;if(d<0){malformed();return;}
   if(!match&&!h[1]){put(" try");block(at("body"));return;}
   later("\n }");
   if(!match&&at("pass_on"))later("\n _ => ?");
   if(h[1]&&!match&&at("pass_on"))later(",");
   each(h,SpliceArm,d);
   if(match){later(" ) {");expr(at("scrutinee"));put(" match (");}
   else{later(" catch {");block(at("body"));put(" try");}
   return;}
  if(is("TailLoop")){
   const U*h=list(e,n,"inits");int d=itemDecl(e,n,"inits");if(!h)return;if(d<0){malformed();return;}
   block(at("body"));
   if(h[1])later(" )");
   for(U k=h[1];k-->0&&!err;){
    const U*i=rec(((const U*)h[0])[k]);if(!i)return;
    const Decl&l=vm.g.d[d];
    expr(field(l,i,"value"));later(" =");typeOf(field(l,i,"ty"));later(":");named(field(l,i,"name"));
    if(k)later(",");}
   put(h[1]?" loop (":" loop");return;}
  if(is("Recur")){const U*h=list(e,n,"args");put(" continue(");leaves(tokCur-2);later(" )");each(h,SpliceExpr,0);return;}
  if(is("Break")||is("Return")||is("Fail")||is("Move")){
   put(is("Break")?" break":is("Return")?" return":is("Fail")?" fail":" move");if(is("Break"))leaves(tokCur-1);expr(at("value"),is("Move")?Operand:Free);return;}
  if(is("Propagate")){later("?");expr(at("value"),Operand);return;}
  if(is("Field")){named(at("field"),true);later(".");expr(at("base"),Operand);return;}
  if(is("Index")){later(" ]");expr(at("index"));later("[");expr(at("base"),Operand);return;}
  if(is("ByteSlice")){later(" ]");expr(at("end"),Operand);later(" ..");expr(at("start"),Operand);later("[");expr(at("base"),Operand);return;}
  if(is("Tuple")){const U*h=list(e,n,"items");if(!h)return;later(h[1]==1?",)":" )");each(h,SpliceExpr,0);put(" (");return;}
  if(is("List")){
   U clause=0;const U*h=list(e,n,"items");if(!h)return;
   if(given(at("clause"),clause)){no("emitted an unsupported node: ListClause");return;}
   put(" [");later(" ]");each(h,SpliceItem,itemDecl(e,n,"items"));return;}
  if(is("Is")){pat(at("pattern"));later(" is");expr(at("base"),Operand);return;}
  if(is("Binary")||is("Unary")){
   bool two=is("Binary");int o=choice(e,n,"op");if(!o)return;
   static constexpr const char*names[]={"Add","Sub","Mul","Div","Rem","BitAnd","BitOr","BitXor","Shl","Shr","And","Or","Eq","Ne","Lt","Le","Gt","Ge"};
   static constexpr const char*signs[]={" +"," -"," *"," /"," %"," &"," |"," ^"," <<"," >>"," &&"," ||"," =="," !="," <"," <="," >"," >="};
   if(!two){
    put(vm.g.eq(o,"Not")?" !":vm.g.eq(o,"Neg")?" -":" ~");
    if(!vm.g.eq(o,"Not")&&!vm.g.eq(o,"Neg")&&!vm.g.eq(o,"BitNot"))unknownKind(o);
    expr(at("operand"),Operand);return;}
   for(int k=0;k<18;k++)if(vm.g.eq(o,names[k])){
    // The left side binds first anyway, so a long chain of one operator needs no brackets.
    const U*l=reach(at("lhs"));if(!l)return;
    bool same=isKind(l,"Binary")&&k!=12&&(k<14)&&choice(e,l,"op")==o;
    expr(at("rhs"),Operand);later(signs[k]);expr(at("lhs"),same?Free:Operand);return;}
   unknownKind(o);return;}
  if(is("Assign")){expr(at("value"));later(" =");expr(at("place"),Operand);return;}
  if(is("Call")){
   U callee=unwrapId(at("callee"));
   const U*h=list(e,n,"args");int d=itemDecl(e,n,"args");if(!h)return;if(d<0){malformed();return;}
   if(callee==~0ull&&h[1]==1&&!unknown(at("callee"))){ // std.meta.copy_expr
    const U*a=rec(*(const U*)h[0]);if(!a)return;
    later(".clone()");expr(field(vm.g.d[d],a,"value"),Operand);return;}
   int j=declAt(callee);if(err)return;
   bool member=at("has_member");
   if(isRule(callee)){
    if(member||h[1]!=1){malformed();return;}
    declared(j);put(".check");later(" ).is_some()");each(h,SpliceArg,d);put("(");return;}
   if(!member&&vm.g.d[j].tag!=Fn&&vm.g.d[j].tag!=Refined){no("called something other than a function, which is not supported");return;}
   declared(j);
   later(" )");each(h,SpliceArg,d);later("(");typeArgs(e,n);
   if(member){put(".");named(at("member"),true);}
   return;}
  if(is("CallClosure")){
   const U*h=list(e,n,"args");int d=itemDecl(e,n,"args");if(d<0){malformed();return;}
   name(at("closure"));put("(");later(" )");each(h,SpliceArg,d);return;}
  if(is("StructInit")||is("EnumInit")||is("StructUpdate")){
   int j=declAt(at("ty"));if(err)return;
   declared(j);
   if(is("EnumInit")){values(e,n);named(at("variant"),true);later(".");}
   else{
    int d=itemDecl(e,n,"fields");const U*h=list(e,n,"fields");if(!h)return;if(d<0){malformed();return;}
    later(" }");
    if(is("StructUpdate")){expr(at("base"));later(h[1]?", ..":" ..");}
    each(h,SpliceInit,d);later(" {");}
   typeArgs(e,n);return;}
  if(is("For")){
   int fd=vm.unwrapNominal(e.params[e.types[int(n[1])]]);const U*f=rec(n[2]);if(!f)return;
   if(fd<0||vm.g.d[fd].tag!=Struct){malformed();return;}
   const Decl&l=vm.g.d[fd];U other=0;
   int sat=vm.findField(l,"source"),sd=sat<0?-1:vm.unwrapNominal(l.types[sat]);if(sd<0){malformed();return;}
   const Decl&sr=vm.g.d[sd];const U*s=node(sr,f[1+sat]);if(!s)return;
   if(given(field(l,f,"else_body"),other)){block(other);later(" else");}
   if(err)return;
   block(field(l,f,"body"));
   if(vm.g.eq(sr.fields[int(s[1])],"Range")){expr(part(sr,s,"end"),Operand);later(" ..");expr(part(sr,s,"start"),Operand);}
   else{
    int c=choice(sr,s,"access");expr(part(sr,s,"seq"),Operand);
    if(!vm.g.eq(c,"Read"))later(vm.g.eq(c,"Inout")?" mut":" move");}
   later(" in");typeOf(field(l,f,"ty"));later(":");pat(field(l,f,"binder"));put(" for");return;}
  if(is("Buffer")){
   int o=choice(e,n,"op");const U*h=list(e,n,"args");if(!o||!h)return;
   bool fresh=vm.g.eq(o,"New"),changes=vm.g.eq(o,"Push")||vm.g.eq(o,"Pop");
   put(fresh?" std.buf.new<":vm.g.eq(o,"Len")?" std.buf.len(":vm.g.eq(o,"Push")?" std.buf.push(":vm.g.eq(o,"Pop")?" std.buf.pop(":" std.buf.get(");
   if(changes)put(" mut");
   later(" )");each(h,SpliceExpr,0);
   if(fresh){later(">(");typeOf(at("elem"));}
   return;}
  unknownKind(x);}

 // ---- Quotes
 // Whether token z of the quote binds a name there.
 D __noinline__ bool binder(int start,int z){
  Job&g=vm.g;
  if(g.k(z)!='a'||g.word(z)||g.upper(z)||g.k(z-1)=='.'||g.k(z-1)=='$'||g.k(z+1)=='.'||g.k(z+1)=='(')return false;
  auto fat=[&](int j){return g.k(j)=='='&&g.k(j+1)=='>'&&g.t[j+1].pos==g.t[j].pos+1;};
  auto ends=[&](int y){return fat(y)||g.word(y)==W("in")||(g.k(y)=='='&&!fat(y));};
  if(g.word(z-1)==W("let")||g.word(z-1)==W("for"))return true;
  // What stands between |..| or before => in a closure, and the state of a loop.
  int o=z-1;
  while(o>start&&!(g.t[o].mate>z&&g.k(o)!='0'&&g.k(o)!=Text)){int m=g.t[o].mate;o=m>start&&m<o&&g.k(o)!='0'&&g.k(o)!=Text?m-1:o-1;}
  if(g.k(o)=='('&&g.word(o-1)==W("loop")&&(g.k(z+1)==':'||g.k(z+1)=='=')&&(g.k(z-1)=='('||g.k(z-1)==','))return true;
  if(g.k(z-1)=='|'&&(g.k(z+1)=='|'||g.k(z+1)==','||g.k(z+1)==':'))return true;
  if(g.k(z+1)==':')return false; // a label
  if(g.k(z-1)==':'&&g.word(z+1)==W("in"))return false; // the type in for x: u64 in
  int y=z+1;
  while(g.k(y)==','&&g.k(y+1)=='a'&&!g.line(y+1))y+=2;
  if(fat(y))return true;
  // Outwards through the brackets of a pattern.
  for(y=z+1;;){
   if(ends(y))return g.k(y)!='='||fat(y)||y>z+1;
   // is Some { value: v }
   if(g.k(y)==','||g.k(y)=='}'||g.k(y)==')'||g.line(y)){
    if(o<=start)return false;
    int q=o-1;while(g.k(q)=='a'&&g.k(q-1)=='.')q-=2;
    if(g.word(q-1)==W("is")||(g.k(q-1)=='.'&&g.word(q-2)==W("is")))return true;
    if(g.k(o-1)!='a'&&g.k(o-1)!=','&&g.k(o-1)!='('&&g.k(o-1)!='{'&&g.word(o-1)!=W("let")&&!g.line(o))return false;
    y=g.t[o].mate+1;
    for(o--;o>start&&!(g.t[o].mate>y&&g.k(o)!='0'&&g.k(o)!=Text);o--){}
    if(g.word(y)==W("if")&&!g.line(y))return true; // a guard
    continue;}
   return false;}}
 // Whether the brace at o opens a record and not a block.
 D bool record(const U*n,int o){
  Job&g=vm.g;
  if(g.k(o)!='{')return g.k(o)=='(';
  if(g.k(o-1)=='a'&&g.k(o-2)!='$')return g.upper(o-1);
  int q=g.k(o-1)==')'?g.t[o-1].mate-1:o-2;
  if(g.k(q)!='$')return false;
  if(g.k(q-1)=='.')return true;
  int at=3;for(int z=int(n[3])+1;z<q;z++)if(g.k(z)=='$'){at+=2;if(g.k(z+1)=='(')z=g.t[z+1].mate;}
  return U(at+1)<=n[0]&&n[at+1]==SpliceDef;}
 // Copies token q with what stood before it.
 D void copy(int q,int start){
  Job&g=vm.g;const Token t=g.t[q],b=g.t[q-1];
  int from=b.pos+b.len,space=t.pos-from;
  bool inside=t.k==Text||t.k==Hole||t.k=='"'||b.k==Text;
  if(q==start+1)space=1;
  else if(space>0&&inside&&space<256){
   // A block string knows its lines and its margin by this.
   if(!countOnly)for(int k=0;k<space;k++)((char*)g.s)[strCur+k]=g.s[from+k];
   strCur+=space;space=0;gap=0;}
  else if(space>0)space=g.line(q)?2:1;
  int id=token(t.k,g.s+t.pos,t.len,t.k=='a'||t.k=='0'||t.k==Text?t.mate:-1,space);
  if(g.word(q)==W("break")||g.word(q)==W("continue"))leaves(id);}
 // The name at q, which the quote means as it stands in its own function. Returns what comes behind it.
 D __noinline__ int ident(const U*n,int q){
  Job&g=vm.g;int start=int(n[3]),end=g.t[start].mate;
  if(g.k(q-1)=='.'||(g.word(q)&&g.word(q)!=W("std"))){copy(q,start);return q+1;}
  bool made=binder(start,q);
  if(!made&&g.k(q+1)==':'&&g.k(q+2)!=':'){copy(q,start);return q+1;} // a label
  bool bound=made;
  for(int z=start+1;z<end&&!bound;z++)bound=g.same(z,q)&&binder(start,z);
  int j=-1,last=q;
  if(!bound){
   Job in=g;in.enter(int(n[2]));
   while(g.k(last+1)=='.'&&g.k(last+2)=='a'&&!g.line(last+1))last+=2;
   for(;last>=q;last-=2){j=findDerivePath(in,q,last);if(j>=0||last==q)break;}
   if(j<0)last=q;}
  if(j>=0&&g.d[j].tag==Enum&&g.k(last+1)=='.'&&g.k(last+3)=='('){
   int z=g.t[last+3].mate+1;
   if(!(g.k(z)=='='&&g.k(z+1)=='>')&&g.k(z)!='|'&&g.word(z)!=W("if")){no("called a tuple variant by its name in a quote, which Blood does not take");return last+1;}}
  // A field given by its name alone.
  if((bound||(j>=0&&last==q))&&(g.k(q-1)=='{'||g.k(q-1)==','||g.line(q))&&(g.k(q+1)==','||g.k(q+1)=='}'||g.line(q+1))){
   int o=q-1;
   while(o>start&&!(g.t[o].mate>q&&g.k(o)!='0'&&g.k(o)!=Text)){int m=g.t[o].mate;o=m>start&&m<o&&g.k(o)!='0'&&g.k(o)!=Text?m-1:o-1;}
   if(o>start&&g.k(o)=='{'&&record(n,o)){copy(q,start);put(":");}}
  if(bound){
   // One of this quote alone: no name that goes in through a splice can mean it.
   char text[80];const Token&t=g.t[q];int len=0;
   for(;len<t.len&&len<56;len++)text[len]=g.s[t.pos+len];
   text[len++]='\'';
   for(U v=U(n)-U(vm.heap);v;v/=10)text[len++]=char('0'+v%10);
   if(g.k(q+1)=='.'&&g.k(q+2)=='a'&&g.k(q+3)=='('&&!g.eq(q+2,"clone")){no("called a method on a value in a quote, where only Type.method(value) is allowed");return q+1;}
   token('a',text,len,-1,g.line(q)?2:1);return q+1;}
  if(j<0){copy(q,start);return q+1;}
  declared(j,g.line(q)?2:g.t[q].pos>g.t[q-1].pos+g.t[q-1].len?1:0);
  return last+1;}
 // From token b>>32 on, behind splice number b&0xffffffff, up to token n if that is not 0. Ends at each splice and
 // goes on when that is written.
 D __noinline__ void quoteFrom(Item i){
  const U*n=(const U*)i.a;
  Job&g=vm.g;int start=int(n[3]),end=i.n?i.n:g.t[start].mate,q=int(i.b>>32),at=int(i.b&0xffffffff);
  auto fat=[&](int j){return g.k(j)=='='&&g.k(j+1)=='>'&&g.t[j+1].pos==g.t[j].pos+1;};
  while(q<end&&!err){
   int c=g.k(q);
   if(c=='a'){q=ident(n,q);continue;}
   if(c=='{'&&g.word(q-1)==W("else")&&g.k(q+1)=='$'&&g.k(q+2)=='a'&&g.k(q+3)=='}'&&U(5+2*at)<=n[0]&&n[4+2*at]==SpliceExpr&&chained(n[5+2*at])){
    push({Template,i.mode,i.n,i.a,U(q+4)<<32|unsigned(at+1)});expr(n[5+2*at]);return;}
   if(c=='{'&&g.k(q-1)!='>'){
    // $enum.Name {} and $enum.$name { ..$fields }: without parts the braces go, and those of a tuple variant
    // are round and hold the values alone.
    int z=g.k(q-1)==')'?g.t[q-1].mate-1:g.k(q-2)=='$'?q-2:q-1;
    bool named=g.k(z-1)=='.'&&(g.k(z-2)==')'||g.k(z-3)=='$');
    if(named&&g.k(q+1)=='}'){q+=2;continue;}
    int b=g.k(q+1)==Range&&g.k(q+2)=='$'?g.k(q+3)=='('?g.t[q+3].mate+1:q+4:0;
    if(named&&b&&(g.k(b)=='}'||(g.k(b)==','&&g.k(b+1)=='}'))&&U(5+2*at)<=n[0]&&n[4+2*at]==Listed+SpliceInit){
     U v=n[5+2*at];const U*h=vm.header(v&&vm.held(v,2)&&*(const U*)v==1?((const U*)v)[1]:v);
     int d=quoteFindMeta(g,"FieldInit");if(!h||d<0){malformed();return;}
     bool plain=numbered(g.d[d],h);
     if(plain||!h[1]){
      push({Template,i.mode,i.n,i.a,U(g.t[q].mate+1)<<32|unsigned(at+1)});
      if(h[1]){put("(");later(" )");each(h,SpliceInit,~d);}
      return;}}}
   if(c==':'&&g.k(q+1)==':'){q+=2;continue;} // ::<
   // Of 0..$n the splice is one value, the end of the range.
   bool many=c==Range&&g.k(q+1)=='$'&&(U(5+2*at)>n[0]||n[4+2*at]>=Listed);
   if(c!='$'&&!many){copy(q,start);q++;continue;}
   int dollar=q+many,behind=g.k(dollar+1)=='('?g.t[dollar+1].mate+1:dollar+2,slot=4+2*at;
   if(U(slot+1)>n[0]){malformed();return;}
   if(n[slot]==SpliceDef&&isRule(n[slot+1])){
    int z=g.k(behind+1)=='$'?g.k(behind+2)=='('?g.t[behind+2].mate+1:behind+3:0;
    int j=declAt(n[slot+1]);
    if(err||g.k(behind)!='('||!z||g.k(z)!=')'||U(slot+3)>n[0]||n[slot+2]!=SpliceExpr){no("used a rule in a way that is not supported");return;}
    declared(j);put(".check(");
    push({Template,i.mode,i.n,i.a,U(z+1)<<32|unsigned(at+2)});later(" ).is_some()");expr(n[slot+3],Free);return;}
   int kind=int(n[slot]),prev=g.k(q-1),next=g.k(behind);U v=n[slot+1];
   if(unknown(v)){err=true;vm.trapUnknown(v);return;}
   if(g.line(q)&&q>start+1)put("\n");
   bool head=q==start+1,foot=behind==end;
   if(many!=(kind>=Listed)){no("put a list where the quote wants one value, or the other way round");return;}
   if(many){
    const U*h=vm.header(v&&vm.held(v,2)&&*(const U*)v==1?((const U*)v)[1]:v);
    if(!h){malformed();return;}
    int what=kind-Listed;
    // Without items, what parts them from the next goes too.
    if(!h[1]&&(next==','||next==';'))behind++;
    push({Template,i.mode,i.n,i.a,U(behind)<<32|unsigned(at+1)});
    static constexpr const char*names[SpliceKinds]={"Expr","Def","Ty","Pat","Step","MatchArm","FieldInit","CallArg","ListItem","PatField"};
    int o=q-1;
    while(o>start&&!(g.t[o].mate>q&&g.k(o)!='0'&&g.k(o)!=Text)){int m=g.t[o].mate;o=m>start&&m<o&&g.k(o)!='0'&&g.k(o)!=Text?m-1:o-1;}
    bool lines=what==SpliceStep||(what==SpliceExpr&&g.k(o)=='{');
    int d=quoteFindMeta(g,names[what]);if(d<0){malformed();return;}
    each(h,what,d,lines);return;}
   push({Template,i.mode,i.n,i.a,U(behind)<<32|unsigned(at+1)});
   bool open_=head?i.mode!=Operand:prev=='{'||prev=='('||prev=='['||prev==','||prev==';'||prev=='='||prev==PlusEq||prev==MinusEq||fat(q-2)||
    g.line(q)||g.word(q-1)==W("break")||g.word(q-1)==W("return")||g.word(q-1)==W("fail");
   bool shut=foot?i.mode!=Operand:next=='}'||next==')'||next==']'||next==','||next==';'||g.line(behind);
   switch(kind){
   case SpliceExpr:{
    bool tail=foot?i.mode==Statement&&(head||prev==';'||g.line(q)):next=='}'&&(prev=='{'||prev==';'||g.line(q));
    if(tail&&open_)stmts(v);
    else expr(v,open_&&shut?(prev==';'||prev=='{'||next==';'?Statement:Free):Operand);
    return;}
   case SpliceDef:{int j=declAt(v);if(!err)declared(j);return;}
   case SpliceTy:typeOf(v);return;
   case SplicePat:pat(v);return;
   case SpliceStep:{int d=quoteFindMeta(g,"Step");if(d<0)malformed();else oneStep(g.d[d],v);return;}
   case SpliceU64:
    if(prev=='.'){malformed();return;}
    number(v,"u64");return;
   case SpliceBool:put(v?" true":" false");return;
   case SpliceStr:
    if(prev=='.'){name(v,0);return;}
    if(g.word(q-1)==W("let")||(next==':'&&g.k(behind+1)!=':'&&(prev=='{'||prev==','||g.line(q)))){name(v);return;}
    quotes(v);return;}
   no("put something into a quote that is not supported");return;}}

 // Writes the braces and all between them. Afterwards strCur and tokCur stand behind.
 D bool run(U body){
  size_t used=vm.heapUsed;
  first=tokCur;nFlats=0;
  // Not through alloc: the code to write is no work of the deriver.
  size_t need=size_t(MaxItems)*sizeof(Item)+size_t(MaxOpen)*sizeof(int);
  if(need>vm.heapCap-used){vm.trapMsg(8,"exceeded heap limit",DeriveHeapPerTask);return false;}
  items=(Item*)(vm.heap+used);open=(int*)(items+MaxItems);
  if(params)for(int k=0;k<opDecl.count&&!err;k++)if(const U*q=rec(params[k]))name(field(*paramDecl,q,"name"));
  block(body);
  while(nItems&&!err){
   Item i=items[--nItems];
   switch(i.kind){
   case Text_:put((const char*)i.a);break;
   case Expression:writeExpr(i.a,i.mode);break;
   case Statements:writeStmts(i.a,i.mode);break;
   case Pattern:writePat(i.a);break;
   case TypeOf:type(emitTy(i.a));break;
   case Name:name(i.a,!i.n);break;
   case Each:next(i);break;
   case Template:quoteFrom(i);break;}}
  if(!err&&nOpen)malformed();
  return !err;}
};
