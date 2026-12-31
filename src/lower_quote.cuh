#pragma once
// Stage A: out-of-line lowering of `quote { ... }` templates to std.meta.Builder calls.
// Kept __noinline__ so non-quote functions pay zero register or stack-frame cost.

D constexpr U quoteSpace(){
 U h=14695981039346656037ull;
 const char*a="std";for(int i=0;a[i];i++)h=(h^(unsigned char)a[i])*1099511628211ull;
 h=(h^'.')*1099511628211ull;
 const char*b="meta";for(int i=0;b[i];i++)h=(h^(unsigned char)b[i])*1099511628211ull;
 return h;}

D int quoteStrLen(const char*s){int n=0;while(s[n])n++;return n;}

D int quoteFindMeta(Lower&l,const char*name){
 U sp=quoteSpace();int len=quoteStrLen(name);
 for(int level=0;level<l.names.levels();level++){
  for(unsigned p=Names::spelled(name,len,sp);;p++){
   int j=l.names.at(level,p);
   if(j<0)break;
   Decl&v=l.d[j];
   if(v.space==sp&&!v.member&&l.eq(v.name,name))return j;}}
 return -1;}

D int quoteEnumTag(Lower&l,int enumDecl,const char*variant){
 if(enumDecl<0||l.d[enumDecl].tag!=Enum)return -1;
 Decl&e=l.d[enumDecl];
 for(int i=0;i<e.count;i++)if(l.eq(e.fields[i],variant))return i;
 return -1;}

D int quoteFindBuilder(Lower&l,int builderDecl){
 if(builderDecl<0)return -1;
 int want=Named+builderDecl;
 for(int i=l.live-1;i>=l.floor;i--){
  int id=l.scope[i];
  if(l.h->locals[id].name>=0&&l.eq(l.h->locals[id].name,"b")&&l.under(l.h->locals[id].ty)==want)return id;}
 return -1;}

D const char* quoteBinOpName(int op){
 switch(op){
  case '+':return "Add";case '-':return "Sub";case '*':return "Mul";case '/':return "Div";case '%':return "Rem";
  case '&':return "BitAnd";case '|':return "BitOr";case '^':return "BitXor";
  case Num::Shl:return "Shl";case Num::Shr:return "Shr";
  case And:return "And";case Or:return "Or";
  case Eq:return "Eq";case Ne:return "Ne";case '<':return "Lt";case Le:return "Le";case '>':return "Gt";case Ge:return "Ge";
  default:return nullptr;}}

D int quoteCall(Lower&l,int bLocal,const char*fnName,int extraArgs,int x){
 int dest=quoteFindMeta(l,fnName);
 if(dest<0){l.fail(5,x);return Bottom;}
 l.emit(Invoke,dest,extraArgs+(bLocal>=0?1:0));
 return l.settle(l.d[dest].ret);}

D void quotePushStrToken(Lower&l,int tok){
 Token v=l.t[tok];
 l.emit(Bytes,v.pos,v.len);}

D __noinline__ int quoteWalk(Lower&l,int bLocal,int exprTy,int defTy,int j,int depth);

// Emit a Vec<CallArg> from an argument list (either a single `..$args` splice or explicit args).
D __noinline__ bool quoteCallArgs(Lower&l,int bLocal,int exprTy,int defTy,int listHead,int x,int depth){
 if(listHead&&!l.node(listHead).next&&l.node(listHead).op==SpliceList){
  l.lower(l.node(listHead).a);return !l.r->error;}
 int callArgDecl=quoteFindMeta(l,"CallArg");
 if(callArgDecl<0){l.fail(5,x);return false;}
 int elemTy=Named+callArgDecl;
 int old=l.live;
 int bufTy=l.types.make(BufOf,elemTy);
 int bufId=l.bind(-1,bufTy);
 l.emit(BufOp,BufNew);l.emit(Store,bufId);
 for(int z=listHead;z&&!l.r->error;z=l.node(z).next){
  Node av=l.node(z);
  if(av.op==SpliceList){l.fail(5,av.pos);l.live=old;return false;}
  const char*wrap="read_arg";int valNode=z;
  if(av.op==Mut){wrap="inout_arg";valNode=av.a;}
  l.emit(Load,bufId);
  quoteWalk(l,bLocal,exprTy,defTy,valNode,depth+1);
  quoteCall(l,-1,wrap,1,av.pos);
  l.emit(BufOp,BufPush);l.emit(Drop);}
 l.emit(Load,bufId);l.emit(Pack,1);
 l.live=old;
 return !l.r->error;}

D __noinline__ int quoteWalk(Lower&l,int bLocal,int exprTy,int defTy,int j,int depth){
 if(l.r->error)return Bottom;
 if(depth>48||stackLow(l.top)){l.fail(8,l.node(j).pos);return Bottom;}
 Node v=l.node(j);int x=v.pos,op=v.op;
 switch(op){
 case Empty:{
  l.address(bLocal);
  return quoteCall(l,bLocal,"unit",0,x);}
 case Splice:{
  int ty=l.under(l.lower(v.a));
  if(ty==exprTy)return exprTy;
  if(ty==U64||ty==Bool||ty==Str){
   int old=l.live,tid=l.bind(-1,ty);l.emit(Store,tid);
   l.address(bLocal);l.emit(Load,tid);l.live=old;
   return quoteCall(l,bLocal,ty==U64?"u64_lit":ty==Bool?"bool_lit":"str_lit",1,x);}
  l.fail(4,x);return Bottom;}
 case Literal:{
  if(l.eq(x,"true")||l.eq(x,"false")){
   l.address(bLocal);l.emit(Push,0,l.eq(x,"true")?1:0);
   return quoteCall(l,bLocal,"bool_lit",1,x);}
  Token tk=l.t[x];U n=0;int k=0;
  for(;k<tk.len;k++){
   char c=l.s[tk.pos+k];if(c=='_')continue;
   if(c<'0'||c>'9')break;
   U d=(U)(c-'0');
   if(n>(~0ull-d)/10){l.fail(4,x);return Bottom;}
   n=n*10+d;}
  bool isU64=(tk.len-k==3&&l.s[tk.pos+k]=='u'&&l.s[tk.pos+k+1]=='6'&&l.s[tk.pos+k+2]=='4');
  if(k<tk.len&&!isU64){l.fail(5,x);return Bottom;}
  l.address(bLocal);l.emit(Push,0,n);
  return quoteCall(l,bLocal,isU64?"u64_lit":"uint_lit",1,x);}
 case Part:{
  l.address(bLocal);
  int a=l.t[x].pos,len=(l.k(x)==Text)?l.t[x].len:0;
  l.emit(Bytes,a,len);
  return quoteCall(l,bLocal,"str_lit",1,x);}
 case Var:{
  l.address(bLocal);quotePushStrToken(l,x);
  return quoteCall(l,bLocal,"local",1,x);}
 case Block:{
  if(!v.a){l.address(bLocal);return quoteCall(l,bLocal,"unit",0,x);}
  if(!l.node(v.a).next){
   if(l.node(v.a).op==SpliceList){
    l.address(bLocal);l.lower(l.node(v.a).a);
    return quoteCall(l,bLocal,"block_stmts",1,x);}
   return quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);}
  // Multi-statement block: push all stmts into Vec<Expr> and call block_stmts.
  int old=l.live;
  int bufTy=l.types.make(BufOf,exprTy);
  int bufId=l.bind(-1,bufTy);
  l.emit(BufOp,BufNew);l.emit(Store,bufId);
  for(int z=v.a;z&&!l.r->error;z=l.node(z).next){
   if(l.node(z).op==SpliceList){l.fail(5,l.node(z).pos);l.live=old;return Bottom;}
   l.emit(Load,bufId);
   quoteWalk(l,bLocal,exprTy,defTy,z,depth+1);
   l.emit(BufOp,BufPush);l.emit(Drop);}
  l.address(bLocal);l.emit(Load,bufId);l.emit(Pack,1);
  l.live=old;
  return quoteCall(l,bLocal,"block_stmts",1,x);}
 case Member:
 case SpliceField:{
  Node base=l.node(v.a);
  if(base.op==Splice){
   int savedNo=l.h->no;
   int bt=l.lower(base.a);
   if(l.under(bt)==defTy){
    int old=l.live,did=l.bind(-1,defTy);l.emit(Store,did);
    l.address(bLocal);l.emit(Load,did);
    if(op==Member)quotePushStrToken(l,x);else l.lower(v.b,Str);
    l.live=old;
    return quoteCall(l,bLocal,"enum_unit",2,x);}
   l.h->no=savedNo;}
  l.address(bLocal);
  quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);
  if(op==Member)quotePushStrToken(l,x);else l.lower(v.b,Str);
  return quoteCall(l,bLocal,"field_expr",2,x);}
 case CallOf:{
  Node cal=l.node(v.a);
  if(cal.op==Splice){
   l.address(bLocal);
   int bt=l.lower(cal.a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.b,x,depth))return Bottom;
   return quoteCall(l,bLocal,"fn_call",2,x);}
  if((cal.op==Member||cal.op==SpliceField)&&l.node(cal.a).op==Splice){
   l.address(bLocal);
   int bt=l.lower(l.node(cal.a).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   if(cal.op==Member)quotePushStrToken(l,cal.pos);else l.lower(cal.b,Str);
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.b,x,depth))return Bottom;
   return quoteCall(l,bLocal,"trait_call",3,x);}
  l.fail(5,x);return Bottom;}
 case Call:{
  if(v.b>0&&l.node(v.b).op==Splice){
   l.address(bLocal);
   int bt=l.lower(l.node(v.b).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   quotePushStrToken(l,x);
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.a,x,depth))return Bottom;
   return quoteCall(l,bLocal,"trait_call",3,x);}
  l.fail(5,x);return Bottom;}
 case QuoteRecord:{
  if(l.node(v.a).op==Splice&&v.b&&!l.node(v.b).next&&l.node(v.b).op==SpliceList){
   l.address(bLocal);
   int bt=l.lower(l.node(v.a).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   l.lower(l.node(v.b).a);
   return quoteCall(l,bLocal,"quote_record",2,x);}
  l.fail(5,x);return Bottom;}
 case Match:{
  if(v.b&&!l.node(v.b).next&&l.node(v.b).op==SpliceList){
   l.address(bLocal);
   quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);
   l.lower(l.node(v.b).a);
   return quoteCall(l,bLocal,"match_expr",2,x);}
  l.fail(5,x);return Bottom;}
 case If:{
  l.address(bLocal);
  quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);
  quoteWalk(l,bLocal,exprTy,defTy,v.b,depth+1);
  quoteWalk(l,bLocal,exprTy,defTy,v.c,depth+1);
  return quoteCall(l,bLocal,"if_expr",3,x);}
 default:{
  const char*bn=quoteBinOpName(op);
  if(bn){
   int binOpDecl=quoteFindMeta(l,"BinOp");
   int tag=quoteEnumTag(l,binOpDecl,bn);
   if(tag<0){l.fail(5,x);return Bottom;}
   l.address(bLocal);
   l.emit(Push,0,tag);
   quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);
   quoteWalk(l,bLocal,exprTy,defTy,v.b,depth+1);
   return quoteCall(l,bLocal,"bin",3,x);}
  l.fail(5,x);return Bottom;}}}

D __noinline__ int quoteExpr(Lower&l,Node v){
 int builderDecl=quoteFindMeta(l,"Builder");
 int exprDecl=quoteFindMeta(l,"Expr");
 int defDecl=quoteFindMeta(l,"Def");
 int bLocal=quoteFindBuilder(l,builderDecl);
 if(builderDecl<0||exprDecl<0||defDecl<0||bLocal<0){l.fail(5,v.pos);return Bottom;}
 int exprTy=Named+exprDecl,defTy=Named+defDecl;
 int inner=quoteWalk(l,bLocal,exprTy,defTy,v.a,0);
 if(l.r->error)return Bottom;
 // Wrap in quote_site(mut b, inner, "") when present, matching upstream Blood.
 if(quoteFindMeta(l,"quote_site")>=0){
  int old=l.live,eid=l.bind(-1,exprTy);l.emit(Store,eid);
  l.address(bLocal);l.emit(Load,eid);l.emit(Bytes,0,0);
  l.live=old;
  return quoteCall(l,bLocal,"quote_site",2,v.pos);}
 return inner;}
