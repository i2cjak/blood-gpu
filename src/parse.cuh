#pragma once
#include "region.cuh"
// Function bodies: tokens to the node vocabulary in tree.cuh. One worker per body.
// Keywords arrive numbered from the lexer, see keywords.cuh.
enum Level{Full,Coalesce,AnyOr,AllAnd,IsTest,Equal,Order,BitOr,BitXor,BitAnd,Shift,Sum,Product,Prefix};
D int prec(int op){
 switch(op){
 case Default:return Coalesce;case Or:return AnyOr;case And:return AllAnd;case Is:return IsTest;
 case Eq:case Ne:return Equal;case '<':case '>':case Le:case Ge:return Order;
 case '|':return BitOr;case '^':return BitXor;case '&':return BitAnd;case Num::Shl:case Num::Shr:return Shift;
 case '+':case '-':return Sum;case '*':case '/':case '%':return Product;
 default:return -1;}}
struct List{int head=0,last=0;};
struct Parser:Cursor{
 Function*f;int depth;
 int basis=0; // see fields
 // False in the head of if, while, for and match, where a brace opens the body.
 bool cons=true;
 D Node& node(int j){return f->tree[j];}
 D int add(int op,int x,int a=0,int b=0,int c=0){
 if(f->nn>=f->nodes-1){fail(8,x);return 0;}
 int j=++f->nn;node(j)={op,x,a,b,c,0,0};return j;}
 D void push(List&l,int v){if(l.head)node(l.last).next=v;else l.head=v;l.last=v;}
 D bool adjacent(int j){return k(j+1)&&t[j+1].pos==t[j].pos+t[j].len;}
 D bool fat(int j){return k(j)=='='&&k(j+1)=='>'&&adjacent(j);}
 D void expectFat(){if(fat(p))p+=2;else fail(3,p);}
 // Nothing on this line can start an operand.
 D bool missing(){int c=k(p);return !c||c==')'||c=='}'||c==']'||c==';'||c==','||line(p);}
 // The infix operator at p, its token count, and whether it is an assignment.
 D int infix(int&width,bool&store){
 int op=k(p),next=k(p+1);width=1;store=false;
 switch(op){
 case PlusEq:store=true;return '+';
 case MinusEq:store=true;return '-';
 case '=':if(fat(p))return 0;store=true;return '=';
 case '<':case '>':
 if(!adjacent(p)||(next!=op&&next!=(op=='<'?Le:Ge)))return op;
 width=2;store=next!=op;return op=='<'?Num::Shl:Num::Shr;
 case '?':if(next!='?'||!adjacent(p))return 0;width=2;return Default;
 case '*':case '/':case '%':case '&':case '|':case '^':
 if(next=='='&&adjacent(p)){width=2;store=true;}
 return op;
 case 'a':return word(p)==W("is")?Is:0;
 case Or:case And:case Eq:case Ne:case Le:case Ge:case '+':case '-':return op;
 default:return 0;}}
 // Half of all operands are a bare name or number with nothing after it. A call for each would
 // save and restore a whole frame.
 D int expr(int minp=Full){
 int first=k(p),after=k(p+1);
 if((after==','||after==')'||after==']'||after=='}'||after==';'||(after=='a'&&!word(p+1)))&&(first=='0'||(first=='a'&&!word(p))))
 return add(first=='0'?Literal:Var,p++);
 return operators(minp);}
 D __noinline__ int operators(int minp);
 D __noinline__ int typed(int j,int name,bool call);
 D __noinline__ int primary();
 D __noinline__ int control(int w);
 D __noinline__ int stmt(int w);
 D __noinline__ int pattern();
 D int open(int minp=Full){bool old=cons;cons=true;int j=expr(minp);cons=old;return j;}
 D int header(int minp=Full){bool old=cons;cons=false;int j=expr(minp);cons=old;return j;}
 // Statements up to and including the closing brace.
 D __noinline__ int statements(int x){
 bool old=cons,plain=false;cons=true;List l;
 while(!r->error&&!take('}')){
 // After an unfinished line, a leading tight minus drops a value by accident.
 int minus=plain&&at('-')&&line(p)&&adjacent(p)?p:-1;
 int w=word(p);int j=w==W("let")||w==W("defer")||w==W("errdefer")?stmt(w):expr();
 push(l,j);
 bool semi=take(';');
 if(at('}'))continue;
 if(!semi&&!line(p))fail(3,p);
 if(minus>=0)fail(3,minus);
 int op=node(j).op;plain=!semi&&op!=Defer&&!(op==LetPat&&node(j).c);}
 cons=old;return add(Block,x,l.head);}
 D int block(){
 if(++depth>200||stackLow(top)){fail(8,p);return 0;}
 int j=statements(expect('{'));depth--;return j;}
 // Whether the brace at p opens a closure: { => , { x, y: T => or { (x: T) -> R =>
 D bool closureAhead(){
 if(!at('{'))return false;
 int q=p+1;if(fat(q))return true;
 if(k(q)=='('){
 q=t[q].mate+1;if(k(q)!=Arrow)return false;
 return typeEnds(q+1)>0;}
 for(int n=0;n<MaxFields;n++){
 int w=word(q);if((w==W("mut")||w==W("move"))&&k(q+1)=='a')q++;
 if(k(q++)!='a')return false;
 if(fat(q))return true;
 if(k(q)==':'){q=typeEnds(q+1);if(q<=0)return false;if(fat(q))return true;}
 if(k(q++)!=',')return false;}
 return false;}
 // The first token at or after q that cannot continue a type, or 0 if that is no
 // comma or =>. Bounded, so a long argument list stays linear.
 D int typeEnds(int q){
 int angle=0;
 for(int n=0;n<64;n++,q++){
 int c=k(q);
 if(c=='<')angle++;
 else if(c=='>'){if(--angle<0)return 0;}
 else if(c=='['||c=='('){if(t[q].mate<q)return 0;q=t[q].mate;}
 else if(c==','){if(!angle)return q;}
 else if(c!='a'&&c!='.'&&c!=Arrow)return fat(q)?q:0;}
 return 0;}
 // Rare constructs stay out of line. Inlined, they widen the frame every expression saves.
 D __noinline__ int closure(){
 int x=expect('{'),ret=0;List l;
 bool paren=take('(');
 while(!r->error&&!(paren?take(')'):fat(p))){
 int mode=eat(W("mut"))?1:word(p)==W("move")&&k(p+1)=='a'?p++,2:0;
 int name=expect('a');push(l,add(ParamDecl,name,take(':')?type():0,mode));
 if(!take(',')&&!(paren?at(')'):fat(p)))fail(3,p);}
 if(paren){expect(Arrow);ret=type();}
 expectFat();
 if(++depth>200||stackLow(top)){fail(8,p);return 0;}
 int body=statements(x);depth--;
 return add(Closure,x,l.head,body,ret);}
 // The closure |a, b: T| body, or || body.
 D __noinline__ int pipeClosure(){
 int x=p,ret=0;List l;
 if(!take(Or)){
 expect('|');
 while(!r->error&&!take('|')){
 int mode=eat(W("mut"))?1:eat(W("move"))?2:0,name=expect('a');
 push(l,add(ParamDecl,name,take(':')?type():0,mode));
 if(!comma()){expect('|');break;}}}
 if(take(Arrow))ret=type();
 int body=expr();return add(Closure,x,l.head,body,ret);}
 // name: value, name, ..base. base stays 0 without an update.
 D int fields(int end,int&base){int l=labelled(end);base=basis;return l;}
 D __noinline__ int labelled(int end){
 bool old=cons;cons=true;List l;int base=0;
 while(!r->error&&!take(end)){
 if(take(Range)){base=expr();take(',');expect(end);break;}
 int name=expect('a'),v=take(':')?expr():add(Var,name);
 for(int q=l.head;q;q=node(q).next)if(same(node(q).pos,name))fail(7,name);
 push(l,add(Member,name,v));
 if(!comma()){expect(end);break;}}
 cons=old;basis=base;return l.head;}
 // Struct fields left out take their default, read at its declaration.
 D void defaults(int decl,int&list){
 Decl&v=d[decl];List l;l.head=list;
 for(int q=list;q;q=node(q).next)l.last=q;
 for(int j=0;j<v.count&&!r->error;j++){
 if(!v.params[j])continue;
 bool given=false;for(int q=list;q;q=node(q).next)given|=same(node(q).pos,v.fields[j]);
 if(given)continue;
 int resume=p;p=v.params[j];int value=open();p=resume;push(l,add(Member,v.fields[j],value));}
 list=l.head;}
 // Arguments up to end. Labels after them form one struct whose type the callee gives.
 D int list(int end){
 bool old=cons;cons=true;List l;
 while(!r->error&&!take(end)){
 int x=p;U w=end==')'?word(p):0;
 if(end==')'&&at('a')&&k(p+1)==':'){int base,v=fields(end,base);push(l,add(Build,x,v,base,-1));break;}
 if(w==W("mut")){p++;push(l,add(Mut,x,expr()));}
 else if(w==W("move")){p++;push(l,add(Move,x,expr()));}
 else push(l,expr());
 if(!comma()){expect(end);break;}}
 cons=old;
 if(end==')'&&cons&&at('{')&&!line(p))push(l,trailing());
 return l.head;}
 D __noinline__ int trailing(){
 if(closureAhead())return closure();
 int x=p;return add(Closure,x,0,block());}
 // On a new line, .Upper is a variant and .name => or .name(...) => is a match arm. Neither is a member.
 D bool arm(){
 if(!at('.')||!line(p))return false;
 if(k(p+1)=='{')return true;
 if(k(p+1)!='a')return false;
 char first=s[t[p+1].pos];if(first>='A'&&first<='Z')return true;
 int q=p+2;if(k(q)=='('&&t[q].mate>q)q=t[q].mate+1;
 return fat(q);}
 // What follows a type argument list that starts at p: ( . { or 0 when it is a comparison.
 D int typeArgs(){
 if(!at('<'))return 0;
 int angle=0;
 for(int n=0,q=p;n<64;n++,q++){
 int c=k(q);
 if(c=='<')angle++;
 else if(c=='>'){if(!--angle){c=k(q+1);return c=='('||c=='.'||(c=='{'&&cons)?c:0;}}
 else if(c=='['||c=='('){if(t[q].mate<q)return 0;q=t[q].mate;}
 else if(c!='a'&&c!='.'&&c!=','&&c!=Arrow)return 0;}
 return 0;}
 D __noinline__ int typeList(){
 List l;expect('<');
 do{int pos=p,ty=type();push(l,add(Empty,pos,ty));}while(!r->error&&take(',')&&!at('>'));
 expect('>');return l.head;}
 D __noinline__ int quoted(int x){
 int j=0;List texts;
 char kind=s[t[x].pos];if(kind=='b'||kind=='c'){fail(5,x);return 0;}
 while(!r->error&&!take('"')){
 int y=p,v;
 if(take(Text))push(texts,v=add(Part,y));
 else if(take(Hole)){v=add(Show,y,open());expect('}');}
 else{fail(3,p);return 0;}
 j=j?add(Cat,y,j,v):v;}
 if(kind=='"'&&t[x].len==3&&!r->error){
 // A block string: the closer's indentation leaves every line, and its newline goes.
 int end=t[p-1].pos,b=end;while(s[b-1]==' '||s[b-1]=='\t')b--;
 for(int q=texts.head;q;q=node(q).next){Token z=t[node(q).pos];node(q).a=1+end-b;node(q).b=z.pos+z.len==b;}}
 return j?j:add(Part,x);}
 D int inclusive(int y,int end){return add(Upto,y,end);}
 // .. or ..= at p.
 D bool range(bool&closed){
 if(!take(Range))return false;
 closed=at('=')&&t[p-1].pos+2==t[p].pos;if(closed)p++;
 return true;}
 // A match guard only reads. Its nodes are the ones added since from.
 D void pure(int from){
 for(int j=from;j<f->nn&&!r->error;j++)switch(node(j).op){
 case Set:case Assign:case Mut:case Move:case Return:case Break:case Continue:case While:case Loop:
 case For:case ForIn:case Fail:case Propagate:case Try:case Defer:fail(4,node(j).pos);}}
 D __noinline__ int arms(bool catching){
 bool old=cons;cons=true;List l;expect('{');
 if(at('}'))fail(3,p);
 while(!r->error&&!take('}')){
 int x=p,pat=pattern(),from=f->nn,guard=eat(W("if"))?expr():0,body;
 if(guard)pure(from);
 expectFat();
 if(catching&&at('?')){
 if(node(pat).op!=PatWild||guard)fail(3,p);
 body=add(Propagate,p++);take(',');if(!at('}'))fail(3,p);
 }else body=expr();
 push(l,add(Arm,x,body,pat,guard));
 if(!comma()&&!at('}')){fail(3,p);break;}}
 cons=old;return l.head;}
 // In a header, a brace after a pattern name belongs to the pattern only when the
 // body, or another test, follows it.
 D bool patternBrace(){
 if(!at('{'))return false;
 if(cons)return true;
 int q=t[p].mate+1;if(q<=p)return false;
 return (k(q)=='{'&&!line(q))||k(q)==And||k(q)==Or;}
 D int patternFields(int&rest){
 List l;expect('{');rest=0;
 while(!r->error&&!take('}')){
 if(take(Range)){rest=1;take(',');expect('}');break;}
 int name=expect('a');push(l,add(PatField,name,take(':')?pattern():0));
 if(!comma()){expect('}');break;}}
 return l.head;}
 D int patternList(){
 List l;
 while(!r->error&&!take(')')){push(l,pattern());if(!comma()){expect(')');break;}}
 return l.head;}
 D int patternOne(){
 int x=p;int w=word(p);
 if(w==W("mut")){fail(3,p);return 0;}
 if(w==W("_")){p++;return add(PatWild,x);}
 if(take('(')){
 int first=patternList();
 return first&&!node(first).next&&k(p-2)!=','?first:add(PatTuple,x,first);}
 if(at('0')||w==W("true")||w==W("false")){p++;if(at(Range))fail(3,p);return add(PatLit,x,add(Literal,x));}
 if(take('-')){int v=expect('0');if(at(Range))fail(3,p);return add(PatLit,x,add(Neg,x,add(Literal,v)));}
 if(take('"'))return add(PatLit,x,quoted(x));
 int name=-1,qualifier=-1;bool dotted=at('.');
 if(!dotted)name=expect('a');
 while(!r->error&&at('.')&&(name<0||t[p].pos==t[p-1].pos+t[p-1].len)){p++;qualifier=name;name=expect('a');dotted=true;}
 if(r->error)return 0;
 int rest=0;
 if(dotted){
 if(patternBrace()){int l=patternFields(rest);return add(PatVariant,name,l,qualifier,rest|2);}
 if(!line(p)&&take('(')){if(at(')'))fail(3,p);return add(PatVariant,name,patternList(),qualifier);}
 return add(PatVariant,name,0,qualifier);}
 if(patternBrace()){int l=patternFields(rest);return add(PatStruct,name,l,0,rest);}
 return add(PatBind,name);}
};
D __noinline__ int Parser::pattern(){
 if(r->error||++depth>200||stackLow(top)){fail(8,p);return 0;}
 int x=p,j=patternOne();
 if(at('|')){List l;push(l,j);while(!r->error&&take('|'))push(l,patternOne());j=add(PatOr,x,l.head);}
 depth--;return j;}
D __noinline__ int Parser::stmt(int w){
 int x=p;
 if(w!=W("let")){
 // defer and errdefer are names before an assignment or a member.
 int c=k(p+1);
 if(line(p+1)||c=='='||c=='.'||c=='('||c==PlusEq||c==MinusEq||c==';'||c=='}')return expr();
 p++;int a=expr();return add(Defer,x,a,w==W("errdefer"));}
 p++;
 int first=word(p);
 if(first==W("mut")&&k(p+1)=='a'){fail(3,p);return 0;}
 if(first==W("assert")&&(k(p+1)=='a'||k(p+1)=='.'||k(p+1)=='(')){
 p++;int pat=pattern();expect('=');int v=expr();return add(LetPat,x,pat,v,add(Assert,x));}
 if(at('a')&&first!=W("_")&&(k(p+1)==':'||k(p+1)=='=')){
 int name=p++,ty=take(':')?type():0;expect('=');return add(Let,name,expr(),ty);}
 int pat=pattern(),ty=take(':')?type():0;expect('=');
 int v=expr();if(ty)v=add(Typed,x,v,ty);
 return add(LetPat,x,pat,v,eat(W("else"))?block():0);}
D __noinline__ int Parser::control(int w){
 int x=p++,j=0;
 switch(w){
 case W("if"):{
 // One loop over the whole else-if chain keeps its nesting off the stack.
 // The If nodes follow their last branch, so node order stays evaluation order.
 int chain=0,e=0;
 for(;;){
 int a=header(),b=block(),n=add(Empty,x,a,b);
 node(n).next=chain;chain=n;if(r->error)return 0;
 if(!eat(W("else"))){e=add(Empty,x);break;}
 if(at('{')){e=block();break;}
 x=p;if(!eat(W("if"))){fail(3,p);break;}}
 for(int q=chain;q;q=node(q).next)e=add(If,node(q).pos,node(q).a,node(q).b,e);
 return e;}
 case W("match"):{int a=header();return add(Match,x,a,arms(false));}
 case W("while"):{int a=header();j=add(While,x,a,block());if(word(p)==W("else"))fail(5,p);return j;}
 case W("loop"):{
 List l;
 if(take('('))while(!r->error&&!take(')')){
 int name=expect('a'),ty=take(':')?type():0;expect('=');push(l,add(Let,name,open(),ty));
 if(!comma()){expect(')');break;}}
 return add(Loop,x,l.head,block());}
 case W("for"):{
 int pat=pattern(),ty=take(':')?type():0;if(!eat(W("in")))fail(3,p);
 int y=p;int m=word(p);int access=m==W("mut")?Mut:m==W("move")?Move:0;if(access)p++;
 int a=header(Coalesce);bool closed;
 if(range(closed)){
 int b=header(Coalesce);if(closed)b=inclusive(y,b);
 if(access||(node(pat).op!=PatBind&&node(pat).op!=PatWild)){fail(4,x);return 0;}
 if(ty)a=add(Typed,y,a,ty);
 j=add(For,node(pat).pos,a,b,block());
 }else{
 if(ty)fail(5,y);
 if(access)a=add(access,y,a);
 j=add(ForIn,x,pat,a,block());}
 if(eat(W("else")))j=add(ForElse,x,j,block());
 return j;}
 case W("break"):return add(Break,x,missing()?0:expr());
 case W("continue"):return add(Continue,x,!line(p)&&take('(')?list(')'):0);
 case W("return"):return add(Return,x,missing()?add(Empty,x):expr());
 case W("try"):{
 if(!at('{'))return add(Try,x,expr(AnyOr));
 int body=block();
 if(word(p)==W("catch")&&k(p+1)=='{'){p++;return add(Try,x,body,arms(true),1);}
 return add(Try,x,body);}
 case W("provide"):{
 // Each entry names a layer with its state. S = L picks one service of L.
 List l;expect('{');
 do{
 int name,as=0;if(at('a')&&k(p+1)=='='){as=p;p+=2;}
 int decl=path(name);if(decl<0)fail(10,name);
 push(l,add(Using,name,take('(')?list(')'):0,as,decl));
 }while(!r->error&&comma()&&!at('}'));
 expect('}');return add(Provide,x,l.head,block());}
 case W("fail"):return add(Fail,x,expr());
 case W("assert"):return add(Assert,x,expr());
 }
 return 0;}
D __noinline__ int Parser::primary(){
 int x=p;
 switch(k(p)){
 case '(':{
 p++;if(take(')'))return add(Empty,x);
 bool old=cons;cons=true;int j=expr();
 if(take(',')){List l;push(l,j);
 while(!r->error&&!take(')')){push(l,expr());if(!comma()){expect(')');break;}}
 j=add(Tuple,x,l.head);}
 else expect(')');
 cons=old;return j;}
 case '-':p++;if(at('0')){int v=p++;return add(Neg,x,add(Literal,v));}return add(Neg,x,expr(Prefix));
 case '!':p++;return add(Not,x,expr(Prefix));
 case '~':p++;return add('~',x,expr(Prefix));
 case '0':p++;return add(Literal,x);
 case '"':p++;return quoted(x);
 case '|':case Or:return pipeClosure();
 case '{':return closureAhead()?closure():block();
 case '[':{
 p++;int first=0;
 if(!at(']')){
 first=open();
 if(take(';')){int n=expect('0');expect(']');return add(Repeat,x,first,n);}
 if(word(p)==W("for"))fail(5,p);
 if(!comma()&&!at(']'))fail(3,p);
 node(first).next=list(']');}
 else p++;
 return add(Vector,x,first);}
 case '.':{
 p++;int base;
 if(at('{')){p++;int l=fields('}',base);return add(Build,x,l,base,-1);}
 int name=expect('a');
 if(!line(p)&&at('{')&&cons&&!closureAhead()){p++;int l=fields('}',base);if(base)fail(3,name);return add(Variant,name,l,2);}
 bool call=!line(p)&&take('(');return add(Variant,name,call?list(')'):0,call);}
 case 'a':break;
 default:fail(3,x);return 0;}
 int w=word(p);
 switch(w){
 case W("true"):case W("false"):p++;return add(Literal,x);
 case W("if"):case W("match"):case W("while"):case W("loop"):case W("for"):
 case W("break"):case W("continue"):case W("return"):return control(w);
 case W("move"):if(k(p+1)=='a'||k(p+1)=='('){p++;return add(Move,x,expr(Prefix));}break;
 case W("provide"):if(k(p+1)=='{')return control(w);break;
 case W("try"):case W("fail"):case W("assert"):{
 // These are names unless an operand follows on the same line.
 int c=k(p+1);
 if(line(p+1))break;
 if(c=='a'?word(p+1)!=W("is"):c=='0'||c=='"'||c=='('||c=='['||c=='{'||c=='!'||c=='~'||(c=='.'||c=='-'?!adjacent(p):false))return control(w);
 break;}
 case W("std"):
 {int svc=sys("Stdio")?0:sys("Env")?1:sys("Fs")?2:sys("Clock")?3:-1,name=0;
 if(svc>=0){expect('.');name=expect('a');}
 else if(sys("write_text")){svc=2;name=p-1;}
 if(svc>=0){expect('(');return add(Call,name,list(')'),-1,svc);}}
 break;
 case W("_"):case W("let"):case W("else"):case W("in"):case W("mut"):fail(3,p);return 0;
 }
 p++;
 int next=typeArgs();
 if(next=='('){int l=typeList();expect('(');return add(Call,x,list(')'),-1-l);}
 if(next){p=x;int ty=type();return add(TypeName,x,ty);}
 if(!line(p)&&take('('))return add(Call,x,list(')'));
 return add(Var,x);}
// Adds the names of a dotted expression to q. False when it is anything else.
D bool dotted(Parser&c,int j,Path&q,int&depth){
 int names[16];
 for(;depth<16;j=c.node(j).a){
 names[depth++]=c.node(j).pos;
 if(c.node(j).op==Var){while(depth)q.add(c,names[--depth]);return true;}
 if(c.node(j).op!=Member)return false;}
 return false;}
// The braces after a name: a closure argument, a struct or a variant with named fields.
D __noinline__ int braces(Parser&c,int j){
 Node v=c.node(j);int base;
 if(c.cons&&c.closureAhead()){
 int z=c.closure();
 if(v.op==Var)return c.add(Call,v.pos,z);
 return c.add(Call,v.pos,z,v.a);}
 c.p++;int l=c.fields('}',base);
 if(v.op==Member){
 // name.Type { } builds a struct of another namespace, Enum.Variant { } a variant.
 Path q;int depth=0,decl=-1;
 if(dotted(c,v.a,q,depth))decl=q.find(c,v.pos);
 if(decl>=0&&c.d[decl].tag==Struct){if(!base)c.defaults(decl,l);return c.add(Build,v.pos,l,base,Named+decl);}
 if(base)c.fail(3,v.pos);return c.add(Variant,v.pos,l,2,v.a);}
 if(!base){int decl=c.find(v.pos);if(decl>=0&&c.d[decl].tag==Struct)c.defaults(decl,l);}
 return c.add(Build,v.pos,l,base,v.op==TypeName?v.a:0);}
// After j.name comes a list of type arguments. Not in operators, whose frame every nested expression pays for.
D __noinline__ int Parser::typed(int j,int name,bool call){
 // The receiver is in no list, so its next holds the type arguments written after the name.
 if(call){int l=typeList();expect('(');node(j).next=l;return add(Call,name,list(')'),j);}
 // a.b.Name<T> before .Variant, .function or { is a type, like Name<T> alone. Parentheses would
 // leave more than two tokens for a part.
 int z=j,parts=1;while(node(z).op==Member){z=node(z).a;parts++;}
 int from=node(z).pos;
 if(node(z).op!=Var||from+2*parts!=name){fail(3,p);return j;}
 p=from;int ty=type();return add(TypeName,from,ty);}
D __noinline__ int Parser::operators(int minp){
 if(r->error||++depth>200||stackLow(top)){fail(8,p);return 0;}
 // Most operands are a bare name or a number.
 int j,first=k(p),after=k(p+1);
 if(first=='0')j=add(Literal,p++);
 else if(first=='a'&&!word(p)&&after!='('&&after!='<')j=add(Var,p++);
 else if(first=='a'&&!word(p)&&after=='('&&!line(p+1)){int x=p;p+=2;j=add(Call,x,list(')'));}
 else j=primary();
 while(!r->error){
 int y=p,c=k(p);
 if(c=='.'){
 if(arm())break;
 p++;
 if(at('0')){j=add(Member,p++,j);continue;}
 int name=expect('a');
 if(at('<'))if(int next=typeArgs()){j=typed(j,name,next=='(');continue;}
 if(!line(p)&&take('('))j=add(Call,name,list(')'),j);
 else j=add(Member,name,j);
 continue;}
 if(c=='?'){if(k(p+1)=='?'&&adjacent(p))break;p++;j=add(Propagate,y,j);continue;}
 if(c!='['&&c!='('&&c!='{')break;
 if(line(p))break;
 if(c=='('){p++;j=add(CallOf,y,j,list(')'));continue;}
 if(c=='['){
 p++;bool closed=false;int lo=at(Range)?0:open(Coalesce);
 if(range(closed)){
 int hi=at(']')?0:open(Coalesce);
 if(closed){if(!hi)fail(3,p);hi=inclusive(y,hi);}
 j=add(Range,y,j,lo,hi);
 }else j=add(Index,y,j,lo);
 expect(']');continue;}
 int op=node(j).op;
 if(op!=Var&&op!=Member&&op!=TypeName)break;
 if(!cons&&word(t[p].mate+1)!=W("is"))break;
 j=braces(*this,j);}
 int op=0,width=0;bool store=false;
 while(!r->error){
 int y=p;op=0;store=false;
 if(minp<=Coalesce&&at('a')&&word(p)==W("catch")&&k(p+1)=='{'&&!line(p)){
 p++;if(node(j).op==Call||node(j).op==CallOf)j=add(Propagate,y,j);
 j=add(Try,y,j,arms(true),1);continue;}
 op=infix(width,store);if(!op||store)break;
 // A leading minus with no space after it starts a new statement.
 if(op=='-'&&line(p)&&adjacent(p))break;
 int pr=prec(op);if(pr<minp)break;
 p+=width;
 if(op==Is){j=add(Is,y,j,pattern());continue;}
 int b=expr(op==Default?pr:pr+1);j=add(op,y,j,b);}
 if(minp==Full&&!r->error){
 int y=p;bool closed;
 if(at(Range)&&!line(p)&&range(closed)){
 int b=expr(Coalesce);j=add(Span,y,j,b,closed);if(at(Range))fail(3,p);}
 else if(store){
 p+=width;int v=expr(),place=node(j).pos;
 if(node(j).op==Var){if(op!='=')v=add(op,y,j,v);j=add(Assign,place,v);}
 else j=add(Set,y,j,v,op=='='?0:op);}}
 depth--;return j;}
KERNEL void __maxnreg__(64) parse(Job g,int part){
 // Out-of-line helpers need the address of a Job. They get a copy, so that g itself needs no place
 // on the stack beside the one in the Parser.
 INDEX+g.base;if(part==Main&&i==g.base)*(volatile bool*)&g.r->started=true;
 if(!g.mine(i,part))return;
 Report localReport;if(!g.worker(localReport,true,Parsing))return;
 Decl&d=g.d[i];if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}
 if(d.tag==Impl){Job q=g;conform(q,d,i);}
 d.region=RegionNone;
 if((d.tag!=Fn&&d.tag!=Test&&d.tag!=Const&&d.tag!=Refined&&!d.standard()&&!(d.tag==Layer&&d.slot))||d.intrinsic)return;
 bool impl=d.owner>=0&&g.d[d.owner].tag==Impl;
 if(impl){Job q=g;conform(q,d,i);if(g.r->error)return;}
 else if(d.tag==Sig)d.home=d.owner;
 else if(d.owner>=0){
 // Find the service operation this one implements. The signatures must agree.
 Decl&l=g.d[d.owner];int s=-1;
 for(int j=0;j<l.arity;j++){
 int q=operation(g,l.params[j],d.name);
 if(q>=0){if(s>=0){g.fail(9,d.name);return;}s=q;d.home=l.params[j];}}
 if(s<0){g.fail(9,d.name);return;}
 Decl&v=g.d[s];d.slot=v.slot;d.io|=l.io;
 bool ok=v.ret==d.ret&&v.count==d.count&&v.arity==d.arity&&v.needs==d.needs;d.fallible=v.fallible;
 for(int q=d.fails;ok&&q;q=g.types.b(q)){int z=v.fails;while(z&&g.types.a(z)!=g.types.a(q))z=g.types.b(z);ok=z;}
 for(int a=0;ok&&a<v.count;a++)ok=d.types[a]==v.types[a];
 for(int a=0;ok&&a<v.needs;a++)ok=d.need[a]==v.need[a];
 if(!ok){g.fail(9,d.name);return;}}
 // The header stays in this worker: every node counts in it.
 Function own=g.f[i],*f=&own;f->nn=0;f->tree[0]={};
 Parser c{{g,d.body,&d},f,0};c.home=d.inside;c.file=d.file;if(impl)c.self=g.d[d.owner].types[0];
 if(d.tag==Fn)d.region=regionOf(c,d);
 if(d.rules){
 // All rules come before the body in the tree. Its last brace is the body's.
 List l;c.p=d.rules;c.cons=false;
 while(!g.r->error&&c.p<d.body){
 int x=c.p;
 if(c.eat(W("requires"))){int a=c.expr();c.push(l,c.add(Rule,x,a));continue;}
 if(!c.eat(W("ensures")))g.fail(3,c.p);
 c.expect('{');x=c.expect('a');c.expectFat();int b=c.open();c.expect('}');c.push(l,c.add(Rule,x,0,b));}
 if(c.p!=d.body)g.fail(3,c.p);
 c.cons=true;int body=c.block();f->root=c.add(Contract,d.body,l.head,body);
 }else if(d.tag==Layer){
 List l;c.p++;
 while(!g.r->error&&c.p<d.end-1){
 if(c.word(c.p)==W("let")){c.push(l,c.stmt(W("let")));continue;}
 int m=c.t[c.p].mate;c.p=m>c.p?m+1:c.p+1;}
 f->root=c.add(Block,d.body,l.head);
 }else if(d.tag==Const||d.tag==Refined){f->root=c.expr();if(c.p!=d.end)g.fail(3,c.p);}
 else f->root=c.block();
 g.f[i]=own;}
