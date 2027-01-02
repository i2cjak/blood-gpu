#pragma once
// Out-of-line lowering of `quote { ... }`. Simple ones become calls of std.meta.Builder. Any other becomes one
// entry of the plan that only plan_text.cuh reads: where its tokens start and the values of its splices.
// Kept __noinline__ so non-quote functions pay zero register or stack-frame cost.

D constexpr U quoteSpace(){
 U h=14695981039346656037ull;
 const char*a="std";for(int i=0;a[i];i++)h=(h^(unsigned char)a[i])*1099511628211ull;
 h=(h^'.')*1099511628211ull;
 const char*b="meta";for(int i=0;b[i];i++)h=(h^(unsigned char)b[i])*1099511628211ull;
 return h;}

D int quoteStrLen(const char*s){int n=0;while(s[n])n++;return n;}

// Takes a Job too, for the writer of plans.
template<class L> D int quoteFindMeta(L&l,const char*name){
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

// Blood 0.0.26 host QuoteDef for the prelude std.Option lineage.
constexpr U QuoteOptionId=7734937836434371375ull;

// Braced enum constructions use the ExprNode builder directly. The labels
// describe generated syntax, so only the spliced handles and names are typed here.
D bool quoteEnumRecord(Lower&l,Node v){
 if(v.op==Variant)return v.b==2&&v.c;
 if(v.op!=QuoteRecord)return false;
 Node cal=l.node(v.a);
 return (cal.op==SpliceField||cal.op==Member)&&l.node(cal.a).op==Splice;}

// Blood 0.0.26's own Def id of std.Option (the same in dev and release). A declaration number here is no Def id.
D __noinline__ int quoteEnumRecordExpr(Lower&l,int bLocal,int exprTy,int defTy,Node v,int depth){
 int x=v.pos,fields=v.op==Variant?v.a:v.b;
 int en=quoteFindMeta(l,"ExprNode"),tag=quoteEnumTag(l,en,"EnumInit"),fi=quoteFindMeta(l,"FieldInit");
 if(tag<0||l.d[en].width(tag)!=4||fi<0||l.d[fi].count!=2){l.fail(5,x);return Bottom;}
 int base=l.pending;
 l.address(bLocal);l.emit(Push,0,tag);l.pending+=2;
 if(v.op==Variant){
  if(l.head(v.c)!=OptionItem){l.fail(5,x);return Bottom;}
  l.emit(Push,0,QuoteOptionId);l.emit(Pack,1);
 }else l.lower(l.node(l.node(v.a).a).a,defTy);
 l.emit(BufOp,BufNew);l.emit(Pack,1); // Vec<Ty>
 l.pending=base+4;
 if(v.op==Variant)quotePushStrToken(l,x);
 else if(l.node(v.a).op==Member)quotePushStrToken(l,l.node(v.a).pos);
 else l.lower(l.node(v.a).b,Str);
 int buf=l.hidden(l.types.make(BufOf,Named+fi));
 l.emit(BufOp,BufNew);l.emit(Store,buf);
 for(int z=fields;z&&!l.r->error;z=l.node(z).next){
  Node f=l.node(z);
  if(f.op!=Member){l.fail(5,f.pos);return Bottom;}
  l.emit(Load,buf);quotePushStrToken(l,f.pos);
  l.pending=base+7;
  quoteWalk(l,bLocal,exprTy,defTy,f.a,depth+1);
  l.emit(Pack,2); // FieldInit { name, value }
  l.emit(BufOp,BufPush);l.emit(Drop);}
 l.emit(Load,buf);l.emit(Pack,1);l.emit(Pack,5);
 l.pending=base;
 return quoteCall(l,bLocal,"push_expr",1,x);}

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

// Pushes the plan's Ty for a type that is written out: a number, bool, str or ().
D bool quoteWrittenTy(Lower&l,int bLocal,int ty,int x){
 static constexpr struct{int ty;const char*name;}numbers[]={{Byte,"U8"},{U16,"U16"},{U32,"U32"},{U64,"U64"},{I8,"I8"},{I16,"I16"},{I32,"I32"},{I64,"I64"},
  {F16,"F16"},{F32,"F32"},{F64,"F64"}};
 const char*kind=nullptr;for(auto&n:numbers)if(n.ty==ty)kind=n.name;
 int tag=quoteEnumTag(l,quoteFindMeta(l,"TyNode"),kind?"Scalar":ty==Bool?"Bool":ty==Str?"Str":ty==Unit?"Unit":"");
 int scalar=kind?quoteEnumTag(l,quoteFindMeta(l,"Scalar"),kind):0;
 if(tag<0||scalar<0){l.fail(5,x);return false;}
 l.address(bLocal);l.emit(Push,0,tag);if(kind)l.emit(Push,0,scalar);l.emit(Pack,kind?2:1);
 return quoteCall(l,bLocal,"push_ty",1,x)!=Bottom;}

// Emit a Vec<Ty> from the type arguments of a call.
D __noinline__ bool quoteTyArgs(Lower&l,int bLocal,int list){
 int ty=quoteFindMeta(l,"Ty"),old=l.live;
 if(ty<0){l.fail(5,l.node(list).pos);return false;}
 int buf=l.bind(-1,l.types.make(BufOf,Named+ty));
 l.emit(BufOp,BufNew);l.emit(Store,buf);
 for(int z=list;z&&!l.r->error;z=l.node(z).next){
  Node a=l.node(z);
  l.emit(Load,buf);
  if(a.op!=Splice){if(!quoteWrittenTy(l,bLocal,a.a,a.pos))break;}
  else if(l.under(l.lower(a.a))!=Named+ty){l.fail(5,a.pos);break;}
  l.emit(BufOp,BufPush);l.emit(Drop);}
 l.emit(Load,buf);l.emit(Pack,1);
 l.live=old;
 return !l.r->error;}

D int quoteSite(Lower&l,int bLocal,int exprTy,int x){
 int eid=l.hidden(exprTy);l.emit(Store,eid);
 l.address(bLocal);l.emit(Load,eid);l.emit(Bytes,0,0);
 return quoteCall(l,bLocal,"quote_site",2,x);}

// Append a wildcard fallback to an arm splice. MatchArm contains only
// arena handles and a bool, so cloning its buffer preserves the input.
D __noinline__ int quoteMatch(Lower&l,int bLocal,int exprTy,int defTy,Node v,int depth){
 if(!v.b||l.node(v.b).op!=SpliceList){l.fail(5,v.pos);return Bottom;}
 Node splice=l.node(v.b);
 int base=l.pending;
 l.address(bLocal);l.pending++;
 quoteWalk(l,bLocal,exprTy,defTy,v.a,depth+1);
 l.pending=base+2;
 int ty=l.lower(splice.a),arm=quoteFindMeta(l,"MatchArm");
 const bool bare=l.types.kind(ty)==BufOf; // in a program with a std.meta of its own
 if(arm<0||(bare?l.types.a(ty):vecElement(l,ty))!=Named+arm){l.fail(4,splice.pos);return Bottom;}
 if(splice.next){
  Node tail=l.node(splice.next);
  if(tail.op!=Arm||tail.next||tail.c||l.node(tail.b).op!=PatWild){l.fail(5,tail.pos);return Bottom;}
  if(!bare)l.emit(Field,0);
  l.emit(BufOp,BufClone);l.emit(Dup);
  l.address(bLocal);
  l.address(bLocal);quoteCall(l,bLocal,"wild_pat",0,tail.pos);
  l.pending=base+6;
  quoteWalk(l,bLocal,exprTy,defTy,tail.a,depth+1);
  if(l.r->error)return Bottom;
  if(!quoteEnumRecord(l,l.node(tail.a)))quoteSite(l,bLocal,exprTy,tail.pos);
  quoteCall(l,bLocal,"arm",2,tail.pos);
  l.emit(BufOp,BufPush);l.emit(Drop);if(!bare)l.emit(Pack,1);}
 l.pending=base;
 return quoteCall(l,bLocal,"match_expr",2,v.pos);}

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
  if(op==Member&&l.eq(x,"None")&&l.head(v.a)==OptionItem){
   l.address(bLocal);l.emit(Push,0,QuoteOptionId);l.emit(Pack,1);quotePushStrToken(l,x);
   return quoteCall(l,bLocal,"enum_unit",2,x);}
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
   int en=-1;
   if(v.c){ // fn_call takes no type arguments, so its node is made here
    en=quoteFindMeta(l,"ExprNode");
    int tag=en<0?-1:quoteEnumTag(l,en,"Call");
    if(tag<0||l.d[en].width(tag)!=5){l.fail(5,x);return Bottom;}
    l.emit(Push,0,tag);}
   int bt=l.lower(cal.a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   if(v.c){
    if(!quoteTyArgs(l,bLocal,v.c))return Bottom;
    l.emit(Push,0,0);l.emit(Bytes,0,0); // has_member, member
    if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.b,x,depth))return Bottom;
    l.emit(Pack,6);
    return quoteCall(l,bLocal,"push_expr",1,x);}
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.b,x,depth))return Bottom;
   return quoteCall(l,bLocal,"fn_call",2,x);}
  if((cal.op==Member||cal.op==SpliceField)&&l.node(cal.a).op==Splice){
   l.address(bLocal);
   int bt=l.lower(l.node(cal.a).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   if(cal.op==Member)quotePushStrToken(l,cal.pos);else l.lower(cal.b,Str);
   if(v.c&&!quoteTyArgs(l,bLocal,v.c))return Bottom;
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.b,x,depth))return Bottom;
   return quoteCall(l,bLocal,v.c?"trait_call_typed":"trait_call",v.c?4:3,x);}
  l.fail(5,x);return Bottom;}
 case Call:{
  if(v.b>0&&l.node(v.b).op==Splice&&!l.node(v.b).next){ // next: type arguments, which CallOf has
   l.address(bLocal);
   int bt=l.lower(l.node(v.b).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   quotePushStrToken(l,x);
   if(!quoteCallArgs(l,bLocal,exprTy,defTy,v.a,x,depth))return Bottom;
   return quoteCall(l,bLocal,"trait_call",3,x);}
  l.fail(5,x);return Bottom;}
 case Variant:
 case QuoteRecord:{
  if(quoteEnumRecord(l,v))return quoteEnumRecordExpr(l,bLocal,exprTy,defTy,v,depth);
  if(op==Variant){l.fail(5,x);return Bottom;}
  if(l.node(v.a).op==Splice&&v.b&&!l.node(v.b).next&&l.node(v.b).op==SpliceList){
   l.address(bLocal);
   int bt=l.lower(l.node(v.a).a);
   if(l.under(bt)!=defTy){l.fail(5,x);return Bottom;}
   l.lower(l.node(v.b).a);
   return quoteCall(l,bLocal,"quote_record",2,x);}
  l.fail(5,x);return Bottom;}
 case Match:return quoteMatch(l,bLocal,exprTy,defTy,v,depth);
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

// In place of an ExprNode: [n, QuoteTokens, function, token of the brace, kind and value of each splice...].
// A kind is a SpliceKind, or Listed plus that of the items.
constexpr U QuoteTokens=0x7fffffff;
enum SpliceKind{SpliceExpr,SpliceDef,SpliceTy,SplicePat,SpliceStep,SpliceArm,SpliceInit,SpliceArg,SpliceItem,SplicePatField,SpliceKinds,
 SpliceU64=SpliceKinds,SpliceBool,SpliceStr,Listed=16};
// Check.a of a quote that only a deriver can evaluate. A program whose main reaches one is refused, see refuseQuotes().
constexpr int QuoteCheck=3;
D __noinline__ int quoteSplice(Lower&l,int ty,int x){
 static constexpr const char*names[SpliceKinds]={"Expr","Def","Ty","Pat","Step","MatchArm","FieldInit","CallArg","ListItem","PatField"};
 if(ty==U64)return SpliceU64;
 if(ty==Bool)return SpliceBool;
 if(ty==Str)return SpliceStr;
 int k=l.types.kind(ty),listed=0;
 if(k==BufOf||k==SliceOf)listed=Listed,ty=l.types.a(ty);
 else if(k==Instance&&vecElement(l,ty))listed=Listed,ty=vecElement(l,ty);
 ty=l.under(ty);
 for(int j=0;j<SpliceKinds;j++)if(int d=quoteFindMeta(l,names[j]);d>=0&&ty==Named+d){
 // A list is read when the code is written, and the deriver may use its own again before that.
 if(listed){if(k==Instance)l.emit(Field,0);l.emit(BufOp,BufClone);if(k==Instance)l.emit(Pack,1);}
 return listed+j;}
 l.fail(4,x);return 0;}
D __noinline__ int quoteTokens(Lower&l,Node v,int bLocal){
 int push=quoteFindMeta(l,"push_expr"),n=3;
 if(push<0){l.fail(5,v.pos);return Bottom;}
 l.emit(Push);l.emit(Check,QuoteCheck,U(unsigned(l.t[v.pos].pos)));
 l.address(bLocal);
 l.emit(Push,0,QuoteTokens);l.emit(Push,0,U(l.self-l.d));l.emit(Push,0,U(v.pos+1));
 int old=l.live;
 for(int z=v.b;z&&!l.r->error;z=l.node(z).next,n+=2){
 int ty=l.under(l.lower(l.node(z).a)),kind=quoteSplice(l,ty,l.node(z).pos),id=l.bind(-1,ty);
 int z1=l.node(z).c;
 if(kind==SpliceExpr&&l.k(z1)=='.'&&l.k(z1+1)=='a'&&l.k(z1+2)=='('&&!l.eq(z1+1,"clone")){l.fail(4,z1+1);return Bottom;} // Type.method($x) is meant
 l.emit(Store,id);l.emit(Push,0,U(kind));l.emit(Load,id);}
 l.live=old;
 l.emit(Pack,n);l.emit(Invoke,push,2);
 return l.settle(l.d[push].ret);}

D __noinline__ int quoteExpr(Lower&l,Node v){
 int builderDecl=quoteFindMeta(l,"Builder");
 int exprDecl=quoteFindMeta(l,"Expr");
 int defDecl=quoteFindMeta(l,"Def");
 int bLocal=quoteFindBuilder(l,builderDecl);
 if(builderDecl<0||exprDecl<0||defDecl<0||bLocal<0){l.fail(5,v.pos);return Bottom;}
 int exprTy=Named+exprDecl,defTy=Named+defDecl,inner=Bottom;
 if(v.c){
 // A program can build a quote too. What it then finds in its builder are the nodes, when quoteWalk knows them.
 bool walked=false;
 const bool program=!l.keeps()&&l.self-l.d>=l.base&&!(l.self->flags&DeriveHelper);
 if(program&&v.c==2){l.fail(8,v.pos);return Bottom;}
 if(v.a&&program){
 const Report before=*l.r;const int no=l.h->no,live=l.live,pending=l.pending,steps=l.typeSteps;
 // That it does not know one is no error, but a limit is one. As in Parser::quoted_, own takes it.
 U unused=0;l.r->own=&unused;l.r->special=0;
 inner=quoteWalk(l,bLocal,exprTy,defTy,v.a,0);
 walked=!l.r->error;
 const bool limit=l.r->error==8;
 *l.r=before;
 if(limit){l.fail(8,v.pos);return Bottom;}
 if(!walked){l.h->no=no;l.live=live;l.pending=pending;l.typeSteps=steps;l.lent=l.headNode=-1;}}
 if(!walked)return quoteTokens(l,v,bLocal);}
 else inner=quoteWalk(l,bLocal,exprTy,defTy,v.a,0);
 if(l.r->error)return Bottom;
 // The record builder already returns the root expression handle.
 Node root=l.node(v.a);
 if(root.op==Block&&root.a&&!l.node(root.a).next&&quoteEnumRecord(l,l.node(root.a)))return inner;
 // So does a call with type arguments, also in braces of its own: Blood puts no site around it.
 while(root.op==Block&&root.a&&!l.node(root.a).next)root=l.node(root.a);
 if(root.op==CallOf&&root.c)return inner;
 // Wrap in quote_site(mut b, inner, "") when present, matching upstream Blood.
 if(quoteFindMeta(l,"quote_site")>=0)return quoteSite(l,bLocal,exprTy,v.pos);
 return inner;}
