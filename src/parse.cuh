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
 case '+':case '-':return Sum;case '*':case '/':case '%':case DivCandidate:case RemCandidate:return Product;
 default:return -1;}}
struct List{int head=0,last=0;};
struct Parser:Cursor{
 Function*f;int depth;
 int basis=0; // see fields
 // False in the head of if, while, for and match, where a brace opens the body.
 bool cons=true,quoting=false,checkingDefaults=false;
 // The loops over a range around p, the innermost first. unwritten has the marks of those whose variable
 // nothing has written yet, writers those of Report.
 struct Counter{int name;bool written;Counter*outer;}*counters=0;
 U unwritten=0,writers=0;
 D __noinline__ void opened(){unwritten=0;for(Counter*c=counters;c;c=c->outer)if(!c->written)unwritten|=mark(c->name);}
 D __noinline__ void writes(int name){
 Counter*c=counters;while(c&&!same(c->name,name))c=c->outer;
 if(c&&!c->written){c->written=true;opened();}}
 D void maybeWrites(int name){if(unwritten&&unwritten&mark(name))writes(name);}
 // A single place in braces denotes that same place for a write. Disconnect
 // the skipped blocks so the ownership walk sees only the assignment path.
 D __noinline__ int writePlace(int root,int op){
 if(quoting||r->error)return root;
 int base=root;bool block=false;
 while(node(base).op==Member||node(base).op==Index||node(base).op==Block){
 Node&v=node(base);
 block|=v.op==Block;
 if(v.op==Block&&(!v.a||node(v.a).next||(op&&op!='='))){
 if(op)fail(4,v.pos);
 return root;}
 base=v.a;}
 if(node(base).op!=Var){
 if(op&&(node(base).op==If||node(base).op==Match||node(root).op==Block))fail(4,node(base).pos);
 return root;}
 if(!block)return root;
 int parent=0,j=root;
 for(;;){
 Node&v=node(j);
 if(v.op==Member||v.op==Index){parent=j;j=v.a;continue;}
 if(v.op!=Block)return root;
 int child=v.a;
 v.a=0;
 if(parent)node(parent).a=child;else root=child;
 j=child;}}
 // Few places have a block in them, and for the others writePlace would change nothing.
 D int placeOf(int j,int op){
 int base=j,o;while((o=node(base).op)==Member||o==Index)base=node(base).a;
 return o==Block||(op&&(o==If||o==Match))?writePlace(j,op):j;}
 // A method may take its receiver, node j, as mut, which the call does not show.
 D int asks(int j,int method){
 int op=node(j).op;
 if(op==Block||op==Member||op==Index)j=placeOf(j,0);
 if(writers&&unwritten&&node(j).op==Var&&writers&mark(method))maybeWrites(node(j).pos);
 return j;}
 D __noinline__ int spliceVal(){
 if(take('(')){bool old=quoting;quoting=false;int v=open();expect(')');quoting=old;return v;}
 int x=expect('a');return add(Var,x);}
 D __noinline__ int quoteTypeArgs(){
 p+=3;List l;
 while(!r->error&&!take('>')){
 int pos=p;
 if(take('$'))push(l,add(Splice,pos,spliceVal()));
 else push(l,add(Empty,pos,type()));
 if(!take(',')&&!at('>')){fail(3,p);break;}}
 return l.head;}
 D __noinline__ int quoteType(){
 int q=p;bool spliced=false;
 while(k(q)&&k(q)!='='&&k(q)!=';'&&k(q)!='}'){
 if(k(q)=='$'){spliced=true;break;}
 q=t[q].mate>q&&k(q)!='0'?t[q].mate+1:q+1;}
 if(!spliced)return type();
 List l;
 while(!r->error&&k(p)&&!at('=')){
 if(take('$'))push(l,spliceVal());
 else if(t[p].mate>p&&!at('0'))p=t[p].mate+1;
 else p++;}
 return l.head?-l.head:-1;}
 D Node& node(int j){return f->tree[j];}
 // Out of line and by value, like failAt: add() is inlined for every node.
 D __noinline__ static void shortAt(Report*r,Token*t,int n,int x){shortBody(r,t[x].k?t[x].pos:n);}
 D int add(int op,int x,int a=0,int b=0,int c=0){
 if(f->nn>=f->nodes-1){shortAt(r,t,n,x);return 0;}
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
 case '<':
 if((next!='<'&&next!=Le)||!adjacent(p))return op;
 width=2;store=next==Le;return Num::Shl;
 // Keep every > separate for type arguments, including A<B<T>>=value.
 case '>':
 if((next!='>'&&next!='=')||!adjacent(p))return op;
 width=2;if(next=='=')return Ge;
 if(k(p+2)=='='&&adjacent(p+1)){width=3;store=true;}
 return Num::Shr;
 case '?':if(next!='?'||!adjacent(p))return 0;width=2;return Default;
 case '*':case '/':case '%':case '&':case '|':case '^':
 if(next=='='&&adjacent(p)){width=2;store=true;}
 return op;
 case 'a':return word(p)==W("is")?Is:0;
 case Or:case And:case Eq:case Ne:case Le:case '+':case '-':return op;
 default:return 0;}}
 // op, or its candidate when the operand at p may be a literal zero. Ordinary division takes a
 // prefix operand. Compound assignments take a whole expression, so even a nonzero first number
 // can start a zero sum. Asked once per division: infix() sees an operator again at every level.
 D int divisor(int op,bool store){
 if((op!='/'&&op!='%')||quoting)return op;
 if(!store){
 int next=k(p);
 if(next=='0'){char lead=s[t[p].pos];if(lead>='1'&&lead<='9')return op;}
 else if(next!='('&&next!='{'&&next!='-'&&next!='~')return op;}
 return op=='/'?DivCandidate:RemCandidate;}
 // Half of all operands are a bare name or number with nothing after it. A call for each would
 // save and restore a whole frame.
 D int expr(int minp=Full){
 int first=k(p),after=k(p+1);
 if((after==','||after==')'||after==']'||after=='}'||after==';'||(after=='a'&&!word(p+1)))&&(first=='0'||(first=='a'&&!word(p))))
 return add(first=='0'?Literal:Var,p++);
 return parseOper(minp);}
 // The compiler places functions by name. The helpers that most code runs are therefore called parseXxxx, nine
 // letters each, and lie side by side (tests/placement.py): parseBody the statements of a block, parseDeps the layers
 // after provide, parseGive a provide block, parseList arguments and elements, parseOper an expression with its
 // operators, parsePrim a single operand, parseStmt let and defer.
 D __noinline__ int parseOper(int minp);
 D __noinline__ int taskGroup(){
 int x=p;p+=2;List arms;
 while(!r->error&&!at('}')){
 int start=p,body=expr();
 if(r->error)return 0;
 push(arms,add(TaskFork,start,0,body));
 if(!take(','))break;}
 if(!arms.head||(!node(arms.head).next&&!eq(x,"race_ok")))fail(3,x);
 expect('}');
 if(r->error)return 0;
 return add(TaskScope,x,0,add(TaskGroup,x,arms.head));}
 D __noinline__ int typed(int j,int name,int next);
 // Defer a block to parseOper() so parsePrim()'s frame is gone when its statements recurse.
 enum {PendingBlock=-1}; // node numbers are nonnegative
 D __noinline__ int parsePrim();
 D __noinline__ int grouped(int j);
 // Whether the brace at p belongs to with_timeout(..), and is no closure for the call. See grouped().
 D __noinline__ bool timed(){int x=t[p-1].mate-1;return !quoting&&t[x].len==12&&k(x-1)!='.'&&eq(x,"with_timeout");}
 D __noinline__ int control(int w);
 D __noinline__ bool plain(int j,int depth);
 D __noinline__ int quoted_(int x);
 D __noinline__ int branches();
 D __noinline__ int loop();
 D __noinline__ int loopFor(int item=0);
 D __noinline__ int grow(int item);
 D __noinline__ int parseDeps();
 D __noinline__ int parseGive();
 D __noinline__ int system();
 D __noinline__ int parseStmt(int w);
 D __noinline__ int pattern();
 D int open(int minp=Full){bool old=cons;cons=true;int j=expr(minp);cons=old;return j;}
 D int header(int minp=Full){bool old=cons;cons=false;int j=expr(minp);cons=old;return j;}
 // Statements up to and including the closing brace.
 D __noinline__ int parseBody(int x){
 bool old=cons,plain=false;cons=true;List l;
 while(!r->error&&!take('}')){
 // After an unfinished line, a leading tight minus drops a value by accident.
 int minus=plain&&at('-')&&line(p)&&adjacent(p)?p:-1;
 int j;
 if(at(Range)&&quoting&&k(p+1)=='$'){int y=p;p+=2;j=add(SpliceList,y,spliceVal());}
 else{int w=word(p);j=w==W("let")||w==W("defer")||w==W("errdefer")?parseStmt(w):expr();}
 push(l,j);
 bool semi=take(';');
 if(at('}'))continue;
 if(!semi&&!line(p))fail(3,p);
 if(minus>=0)fail(3,minus);
 int op=node(j).op;plain=!semi&&op!=Defer&&!(op==LetPat&&node(j).c);}
 cons=old;return add(Block,x,l.head);}
 D int block(){
 if(++depth>200||stackLow(top)){fail(8,p);return 0;}
 int j=parseBody(expect('{'));depth--;return j;}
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
 // A list comprehension whose item starts at p, or 0. Brackets are skipped whole, so nested lists
 // stay linear. Apart from parsePrim(), whose frame every level of nesting pays for.
 D __noinline__ int gathers(){
 for(int q=p;k(q)&&k(q)!=']'&&k(q)!=','&&k(q)!=';';q=t[q].mate>q?t[q].mate+1:q+1)
 if(q>p&&word(q)==W("for")){int item=p;p=q;return loopFor(item);}
 return 0;}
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
 int body=parseBody(x);depth--;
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
 if(take(Range)){
 if(at('$')&&quoting){int y=p-1;p++;push(l,add(SpliceList,y,spliceVal()));if(!comma()){expect(end);break;}continue;}
 base=expr();take(',');expect(end);break;}
 int name=expect('a'),v=take(':')?expr():add(Var,name);
 for(int q=l.head;q;q=node(q).next)if(node(q).op==Member&&same(node(q).pos,name))fail(7,name);
 push(l,add(Member,name,v));
 if(!comma()){expect(end);break;}}
 cons=old;basis=base;return l.head;}
 // Struct fields left out take their default, read at its declaration.
 D __noinline__ int defaults(int decl,int list){
 Decl&v=d[decl];List l;l.head=list;
 U space=home;int back=reads;enter(decl);
 for(int j=0;j<v.count&&!r->error;j++){
 if(!v.params[j])continue;
 bool given=false;for(int q=list;q;q=node(q).next)given|=same(node(q).pos,v.fields[j]);
 if(given)continue;
 if(!l.last)for(int q=list;q;q=node(q).next)l.last=q;
 int resume=p,first=f->nn+1;p=v.params[j];int value=open();p=resume;
 int op=node(value).op;
 int mark=v.space!=space||v.inside!=space||op!=Literal?decl+1:0;
 int field=add(Member,v.fields[j],value,mark);push(l,field);
 // In parameter and payload defaults, defaultValue checks names before lowering.
 // Record the span of each inserted expression so nested fields can be skipped.
 if(checkingDefaults&&field)node(field).ty=first;}
 home=space;reads=back;
 return l.head;}
 // Arguments up to end. Labels after them form one struct whose type the callee gives.
 D int parseList(int end){
 bool old=cons;cons=true;List l;
 while(!r->error&&!take(end)){
 int x=p;U w=end==')'?word(p):0;
 if(at(Range)&&quoting&&k(p+1)=='$'){p+=2;push(l,add(SpliceList,x,spliceVal()));}
 else if(end==')'&&at('a')&&k(p+1)==':'){int base,v=fields(end,base);push(l,add(Build,x,v,base,-1));break;}
 else if(w==W("mut")){p++;int v=expr();if(node(v).op!=Var)v=placeOf(v,0);if(node(v).op==Var)maybeWrites(node(v).pos);push(l,add(Mut,x,v));}
 else if(w==W("move")){p++;push(l,add(Move,x,expr()));}
 else push(l,expr());
 if(!comma()){expect(end);break;}}
 cons=old;
 if(end==')'&&cons&&at('{')&&!line(p)&&!timed())push(l,trailing());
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
 D int typeArgs(){return afterTypes<false>(cons);}
 // The same in a call. In line, its loop takes two more registers, which parsePrim() saves for every level of nesting.
 D __noinline__ int typesAhead(){return typeArgs();}
 D __noinline__ int typeList(){
 List l;expect('<');
 do{int pos=p,ty=type();push(l,add(Empty,pos,ty));}while(!r->error&&take(',')&&!at('>'));
 expect('>');return l.head;}
 D __noinline__ int quoted(int x){
 int j=0;List texts;
 char kind=s[t[x].pos];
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
 // A match guard only reads. Its nodes are the ones after from.
 D void pure(int from){
 for(int j=from+1;j<=f->nn&&!r->error;j++)switch(node(j).op){
 case Set:case Assign:case Mut:case Move:case Return:case Break:case Continue:case While:case Loop:
 case For:case ForIn:case ForElse:case Fail:case Propagate:case Try:case Defer:case Assert:case Closure:case Show:fail(5,node(j).pos);}}
 // A rule reads even less: it makes no string or enum value and copies nothing.
 D __noinline__ void ruled(int from){
 pure(from);
 for(int j=from+1;j<=f->nn&&!r->error;j++){Node&n=node(j);
 if((n.op==Variant&&n.a)||(n.op==Call&&n.b>0&&(n.a?upper(n.pos):eq(n.pos,"clone"))))fail(5,n.pos);}}
 D __noinline__ int arms(bool catching){
 bool old=cons;cons=true;List l;expect('{');
 if(at('}'))fail(3,p);
 while(!r->error&&!take('}')){
 if(at(Range)&&quoting&&k(p+1)=='$'){int y=p;p+=2;push(l,add(SpliceList,y,spliceVal()));if(!comma()&&!at('}')){fail(3,p);break;}continue;}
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
 // In a header, a brace after a pattern name belongs to the pattern when the body, another test or another
 // pattern follows it. One that starts like a list of fields, `a,` `a:` or `..`, always does. `{ a }` does before
 // a body on a line of its own, if it opens on the line of the name.
 D bool patternBrace(){
 if(!at('{'))return false;
 if(cons)return true;
 int q=t[p].mate+1;if(q<=p)return false;
 if((k(q)=='{'&&!line(q))||k(q)==And||k(q)==Or||k(q)=='|')return true;
 if(k(p+1)==Range)return k(p+2)!='=';
 if(k(p+1)=='a'&&(k(p+2)==','||(k(p+2)==':'&&k(p+3)!='=')))return true;
 return k(q)=='{'&&!line(p)&&k(p+1)=='a'&&k(p+2)=='}';}
 D bool binds(int j){Node&v=node(j);return (v.op==PatBind&&!v.c&&!upper(v.pos))||(v.op==PatField&&!v.a);}
 // A pattern binds a name once. head is the first of two or more items next to each other, whose
 // nodes follow one another, each item last. The alternatives of one item may repeat a name.
 D __noinline__ void distinct(int head){
 int first=head;while(node(first).op!=PatLit&&node(first).a)first=node(first).a;
 for(int before=head,item=node(head).next;item;before=item,item=node(item).next){
 if(item-first>1000){fail(8,node(item).pos);return;} // keeps the pairs few
 for(int z=before+1;z<=item;z++)if(binds(z))
 for(int q=first;q<=before;q++)if(binds(q)&&same(node(q).pos,node(z).pos)){fail(7,node(z).pos);return;}}}
 // The alternatives of a pattern bind the same names, as an arm reads them whichever matched. Their nodes
 // lie as in distinct.
 D __noinline__ void alike(int head){
 int first=head;while(node(first).op!=PatLit&&node(first).a)first=node(first).a;
 auto within=[&](int from,int to,int low,int high){
 for(int z=from;z<=to;z++)if(binds(z)){
 int q=low;while(q<=high&&!(binds(q)&&same(node(q).pos,node(z).pos)))q++;
 if(q>high)return false;}
 return true;};
 auto count=[&](int from,int to){int n=0;for(int z=from;z<=to;z++)n+=binds(z);return n;};
 int names=count(first,head);
 for(int before=head,item=node(head).next;item;before=item,item=node(item).next){
 int more=count(before+1,item);if(!names&&!more)continue;
 if(U(names)*(item-before)+U(more)*(head-first+1)>2000000){fail(8,node(item).pos);return;} // bounds the comparisons
 if(!within(first,head,before+1,item)||!within(before+1,item,first,head)){fail(5,node(item).pos);return;}}}
 D int patternFields(int&rest){
 bool old=cons;cons=true;List l;expect('{');rest=0;
 while(!r->error&&!take('}')){
 if(take(Range)){rest=1;take(',');expect('}');break;}
 int name=expect('a');push(l,add(PatField,name,take(':')?pattern():0));
 if(!comma()){expect('}');break;}}
 if(!r->error&&l.head&&node(l.head).next)distinct(l.head);
 cons=old;return l.head;}
 D int patternList(){
 bool old=cons;cons=true;List l;
 while(!r->error&&!take(')')){push(l,pattern());if(!comma()){expect(')');break;}}
 if(!r->error&&l.head&&node(l.head).next)distinct(l.head);
 cons=old;return l.head;}
 D int patternOne(){
 int x=p;int w=word(p);
 if(w==W("mut")){fail(3,p);return 0;}
 if(w==W("_")){p++;return add(PatWild,x);}
 if(at('$')&&quoting){
 p++;int sp=add(Splice,x,spliceVal()),rest=0;
 if(at('.')){
 p++;int name=expect('a');
 if(patternBrace()){int l=patternFields(rest);return add(PatVariant,name,l,-1-sp,rest|2);}
 if(!line(p)&&take('(')){if(at(')'))fail(3,p);return add(PatVariant,name,patternList(),-1-sp);}
 return add(PatVariant,name,0,-1-sp);}
 if(patternBrace()){int l=patternFields(rest);return add(PatStruct,x,l,sp,rest);}
 return sp;}
 if(take('(')){
 int first=patternList();
 return first&&!node(first).next&&k(p-2)!=','?first:add(PatTuple,x,first);}
 if(at('0')||w==W("true")||w==W("false")){p++;if(at(Range))fail(3,p);return add(PatLit,x,add(Literal,x));}
 if(take('-')){int v=expect('0');if(at(Range))fail(3,p);return add(PatLit,x,add(Neg,x,add(Literal,v)));}
 if(take('"')){if(s[t[x].pos]=='b'||s[t[x].pos]=='c')fail(3,x);return add(PatLit,x,quoted(x));}
 int name=-1,qualifier=-1;bool dotted=at('.');
 if(!dotted)name=expect('a');
 while(!r->error&&at('.')&&(name<0||t[p].pos==t[p-1].pos+t[p-1].len)){p++;qualifier=name;name=expect('a');dotted=true;}
 if(r->error)return 0;
 int rest=0;
 if(dotted){
 if(patternBrace()){int l=patternFields(rest);return add(PatVariant,name,l,qualifier,rest|2);}
 if(!line(p)&&take('(')){if(at(')'))fail(3,p);return add(PatVariant,name,patternList(),qualifier);}
 if(qualifier>=0&&!quoting){
 int end=p;p=x;int j=dottedPath();p=end;
 if(j>=0&&d[j].tag==Const)return add(PatBind,name,0,0,j+1);}
 return add(PatVariant,name,0,qualifier);}
 if(patternBrace()){int l=patternFields(rest);return add(PatStruct,name,l,0,rest);}
 // The dot of a variant is optional. Upper case tells a bare one from a binding.
 if(!line(p)&&take('(')){if(at(')'))fail(3,p);return add(PatVariant,name,patternList(),-1);}
 if(upper(name)){int j=find(name);if(j<0||d[j].tag!=Const)return add(PatVariant,name,0,-1);}
 return add(PatBind,name);}
};
D __noinline__ int Parser::pattern(){
 if(r->error||++depth>200||stackLow(top)){fail(8,p);return 0;}
 int x=p,j=patternOne();
 if(at('|')){List l;push(l,j);while(!r->error&&take('|'))push(l,patternOne());if(!r->error)alike(l.head);j=add(PatOr,x,l.head);}
 depth--;return j;}
D __noinline__ int Parser::parseStmt(int w){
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
 if(at('$')&&quoting){
 p++;int nm=spliceVal(),tyExpr=0;
 if(take(':')){if(take('$'))tyExpr=spliceVal();else tyExpr=add(Empty,p,type());}
 expect('=');return add(QuoteLet,0,expr(),tyExpr,nm);}
 // In check mode boolean literals are refutable patterns. Builds still
 // skip this diagnostic until they can distinguish unreachable bodies.
 bool boolean=first==W("true")||first==W("false");
 if(at('a')&&first!=W("_")&&(!boolean||r->entry!=CheckPackage)&&(k(p+1)==':'||k(p+1)=='=')){
 int name=!first||boolean?p++:declaredName();
 if(take(':')){
 int ty=quoting?quoteType():type();expect('=');
 if(ty<0)return add(QuoteLet,name,expr(),ty==-1?0:-ty,0);
 return add(Let,name,expr(),ty);}
 expect('=');return add(Let,name,expr(),0);}
 int pat=pattern(),ty=take(':')?type():0;expect('=');
 int v=expr();if(ty)v=add(Typed,x,v,ty);
 return add(LetPat,x,pat,v,eat(W("else"))?block():0);}
// Apart from control(), whose frame every nested branch pays for: these need more of it.
D __noinline__ int Parser::loop(){
 int x=p++;
 List l;
 if(take('('))while(!r->error&&!take(')')){
 int name=expect('a'),ty=take(':')?type():0;expect('=');push(l,add(Let,name,open(),ty));
 if(!comma()){expect(')');break;}}
 return add(Loop,x,l.head,block());}
// The rest of [e for p in xs if c], from its condition on. The item e stands at token item, but is
// evaluated last, so its nodes come last.
D __noinline__ int Parser::grow(int item){
 int x=p,c=eat(W("if"))?open():0,end=p;expect(']');
 if(r->error)return 0;
 p=item;int j=open();
 if(word(p)!=W("for")){fail(3,p);return 0;}
 p=end+1;j=add(Grow,item,j);
 return c?add(If,x,c,j,add(Empty,x)):j;}
// A for loop, or with item the one of a list comprehension.
D __noinline__ int Parser::loopFor(int item){
 int x=p++,j;
 int pat=pattern(),ty=0;if(node(pat).op==PatBind&&node(pat).c)fail(4,x); // names no variable
 if(take(':')){if(at('$')&&quoting){p++;ty=-spliceVal();}else ty=type();}
 if(!eat(W("in")))fail(3,p);
 int y=p;int m=word(p);int access=m==W("mut")?Mut:m==W("move")?Move:0;if(access)p++;
 if(item&&access==Mut)fail(3,y);
 int a=header(Coalesce);bool closed;
 if(range(closed)){
 int b=header(Coalesce);if(closed)b=inclusive(y,b);
 if(access||(node(pat).op!=PatBind&&node(pat).op!=PatWild)){fail(4,x);return 0;}
 if(ty>0)a=add(Typed,y,a,ty);
 // Each pass has a variable of its own, so writing it never moves the counter. Only a loop that
 // writes it pays for that: its node has the type Unit, and Lower::loops makes the copy.
 Counter here{node(pat).pos,node(pat).op!=PatBind,counters};counters=&here;opened();
 int body=item?grow(item):block();counters=here.outer;opened();
 j=add(For,here.name,a,b,body);
 if(here.written&&node(pat).op==PatBind)node(j).ty=Unit;
 }else{
 if(ty>0)node(pat).next=ty;
 if(access)a=add(access,y,a);
 j=add(ForIn,x,pat,a,item?grow(item):block());}
 if(item){int g=node(j).c;return add(Gather,item-1,j,node(g).op==If?node(g).b:g);}
 if(eat(W("else")))j=add(ForElse,x,j,block());
 return j;}
// The entries of provide { .. }. Each names a layer with its state. S = L picks one service of L.
D __noinline__ int Parser::parseDeps(){
 List l;expect('{');
 do{
 int name,as=0,q=p;while(k(q)=='a'&&k(q+1)=='.')q+=2;
 if(k(q)=='a'&&k(q+1)=='='){as=1+path(name);if(!as)fail(10,name);p++;}
 int decl=path(name);if(decl<0)fail(10,name);
 push(l,add(Using,name,take('(')?parseList(')'):0,as,decl));
 }while(!r->error&&comma()&&!at('}'));
 expect('}');return l.head;}
// A call of std.sys, or 0 with p where it was.
D __noinline__ int Parser::system(){
 int x=p,svc=sys("Stdio")?0:sys("Env")?1:sys("Fs")?2:sys("Clock")?3:-1,name=0;
 if(svc<0&&sys("write_text")){svc=2;name=p-1;}
 if(svc<0||declared(p-1)){p=x;return 0;}
 if(!name){expect('.');name=expect('a');}
 if(at('.')){p=x;return 0;} // an operation of the service std.sys.Stdio.Name
 expect('(');return add(Call,name,parseList(')'),-1,svc);}
// if at p. Apart from control, whose frame every nested if would pay for.
D __noinline__ int Parser::branches(){
 int x=p++;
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
// provide at p. Apart from control for the same reason.
D __noinline__ int Parser::parseGive(){int x=p++,a=parseDeps();return add(Provide,x,a,block());}
D __noinline__ int Parser::control(int w){
 int x=p++,j=0;
 switch(w){
 case W("match"):{int a=header();return add(Match,x,a,arms(false));}
 case W("while"):{int a=header();j=add(While,x,a,block());if(word(p)==W("else"))fail(5,p);return j;}
 case W("break"):return add(Break,x,missing()?0:expr());
 case W("continue"):return add(Continue,x,!line(p)&&take('(')?parseList(')'):0);
 case W("return"):return add(Return,x,missing()?add(Empty,x):expr());
 case W("try"):{
 if(!at('{'))return add(Try,x,expr(AnyOr));
 int body=block();
 if(word(p)==W("catch")&&k(p+1)=='{'){p++;return add(Try,x,body,arms(true),1);}
 return add(Try,x,body);}
 case W("scope"):{
 int limit=0;
 if(take('(')){
 if(!eq(p,"max_concurrency")){fail(3,p);return 0;}
 p++;expect('=');limit=expect('0');expect(')');}
 if(r->error)return 0;
 return add(TaskScope,x,limit,block());}
 case W("fork"):return add(TaskFork,x,0,block());
 case W("fail"):return add(Fail,x,expr());
 case W("assert"):return add(Assert,x,expr());
 }
 return 0;}
// Whether node j names std.Option.
D __noinline__ bool dotted(Parser&c,int j,Path&q,int&depth);
D __noinline__ bool optional(Parser&c,int j){
 if(!j)return false;
 const Node v=c.node(j);
 if(v.op==TypeName)return v.a==Named+OptionItem||c.types.kind(v.a)==OptionOf;
 if(v.op==Var)return c.find(v.pos)==OptionItem;
 Path q;int depth=0;
 return v.op==Member&&dotted(c,v.a,q,depth)&&q.find(c,v.pos)==OptionItem;}
// Whether the quote's node j has only forms that quoteWalk turns into calls of the builder. What a call
// or a record means hangs on the type of its head, so those are not among them.
D __noinline__ bool Parser::plain(int j,int depth){
 if(depth>48||stackLow(top))return false;
 Node v=node(j);
 switch(v.op){
 case Empty:case Splice:case Part:return true;
 case Literal:{
 if(k(v.pos)=='a')return true;
 Token x=t[v.pos];int z=0;
 while(z<x.len&&((s[x.pos+z]>='0'&&s[x.pos+z]<='9')||s[x.pos+z]=='_'))z++;
 return z==x.len||(x.len-z==3&&s[x.pos+z]=='u'&&s[x.pos+z+1]=='6'&&s[x.pos+z+2]=='4');}
 case Block:
 if(v.a&&!node(v.a).next&&node(v.a).op==SpliceList)return true;
 for(int z=v.a;z;z=node(z).next)if(!plain(z,depth+1))return false;
 return true;
 case Member:if(eq(v.pos,"None")&&optional(*this,v.a))return true;
 case SpliceField:return plain(v.a,depth+1);
 case Match:{
 if(!v.b||node(v.b).op!=SpliceList||!plain(v.a,depth+1))return false;
 if(!node(v.b).next)return true;
 Node z=node(node(v.b).next);
 return z.op==Arm&&!z.next&&!z.c&&node(z.b).op==PatWild&&plain(z.a,depth+1);}
 case If:return plain(v.a,depth+1)&&plain(v.b,depth+1)&&plain(v.c,depth+1);
 // As quoteEnumRecord in lower_quote.cuh has it.
 case Variant:case QuoteRecord:{
 if(v.op==Variant){if(v.b!=2||!optional(*this,v.c))return false;}
 else if(int q=node(v.a).op;(q!=SpliceField&&q!=Member)||node(node(v.a).a).op!=Splice)return false;
 for(int z=v.op==Variant?v.a:v.b;z;z=node(z).next)if(node(z).op!=Member||!plain(node(z).a,depth+1))return false;
 return true;}
 default:return prec(v.op)>=0&&v.op!=Is&&v.op!=Default&&plain(v.a,depth+1)&&plain(v.b,depth+1);}}
// The braces of a quote, at p. Only their tree, when quoteWalk knows all of it, else also the values of the
// splices: then whoever writes the plan's code copies the tokens around them, see plan_text.cuh. The tree is
// missing when they do not parse as code. c is 2 when that is for their depth.
D __noinline__ int Parser::quoted_(int x){
 if(quoting){fail(5,x);return 0;}
 int start=p,from=f->nn,end=t[p].mate,deep=depth;
 bool old=cons;Counter*loops=counters;Report before=*r;
 // What does not parse here is no error yet, so nobody else hears of it: own takes it. The first one counts.
 U unused=0;r->own=&unused;r->special=0;quoting=true;int body=block();quoting=false;
 const bool whole=!r->error,known=whole&&plain(body,0),limit=r->error==8;
 *r=before;cons=old;depth=deep;counters=loops;
 if(known)return add(Quote,x,body);
 if(!whole){f->nn=from;body=0;}
 List l;
 for(int q=start+1;q<end&&!r->error;q++){
 if(word(q)==W("quote")&&k(q+1)=='{'){fail(5,q);return 0;}
 // Blood wants the type written here, and no text with holes. An is that binds is not for a quote either.
 if((word(q)==W("let")||word(q)==W("for"))&&k(q+1)=='a'&&!word(q+1)&&!upper(q+1)&&k(q+2)!=':'){fail(5,q+1);return 0;}
 if(k(q)==Hole){fail(5,q);return 0;}
 if(word(q)==W("is")){
 int z=q+1;while(k(z)=='a'||k(z)=='.'||k(z)=='$')z++;
 if(k(z)=='{'&&k(z+1)=='a'&&!line(z)&&(k(t[z].mate+1)=='{'||k(t[z].mate+1)==And||k(t[z].mate+1)==Or)){fail(5,z);return 0;}}
 if(k(q)!='$')continue;
 p=q+1;int v=spliceVal();push(l,add(Splice,q,v,0,p));q=p-1;}
 p=end+1;return add(Quote,x,body,l.head,limit?2:1);}
D __noinline__ int Parser::parsePrim(){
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
 case '{':return closureAhead()?closure():PendingBlock;
 case '$':if(quoting){p++;return add(Splice,x,spliceVal());}fail(3,x);return 0;
 case '[':{
 p++;int first=0;
 if(!at(']')){
 if(at(Range)&&quoting&&k(p+1)=='$'){int y=p;p+=2;first=add(SpliceList,y,spliceVal());}
 else if(int j=gathers())return j;
 else first=open();
 if(take(';')){int n=expect('0');expect(']');return add(Repeat,x,first,n);}
 if(!comma()&&!at(']'))fail(3,p);
 node(first).next=parseList(']');}
 else p++;
 return add(Vector,x,first);}
 case '.':{
 p++;int base;
 if(at('{')){p++;int l=fields('}',base);return add(Build,x,l,base,-1);}
 int name=expect('a');
 if(!line(p)&&at('{')&&cons&&!closureAhead()){p++;int l=fields('}',base);if(base)fail(3,name);return add(Variant,name,l,2);}
 bool call=!line(p)&&take('(');return add(Variant,name,call?parseList(')'):0,call);}
 case 'a':break;
 default:fail(3,x);return 0;}
 int w=word(p);
 switch(w){
 case 0:break;
 case W("true"):case W("false"):p++;return add(Literal,x);
 case W("if"):return branches();
 case W("match"):case W("while"):
 case W("break"):case W("continue"):case W("return"):return control(w);
 case W("loop"):return loop();
 case W("for"):return loopFor();
 case W("move"):if(k(p+1)=='a'||k(p+1)=='('||(k(p+1)=='$'&&quoting)){p++;return add(Move,x,expr(Prefix));}break;
 case W("scope"):if(cons&&!quoting&&(k(p+1)=='{'||k(p+1)=='('))return control(w);break;
 case W("fork"):if(cons&&!quoting&&k(p+1)=='{')return control(w);break;
 case W("provide"):if(k(p+1)=='{')return parseGive();break;
 case W("quote"):if(cons&&k(p+1)=='{'){if(quoting){fail(5,x);return 0;}p++;return quoted_(x);}break;
 case W("try"):case W("fail"):case W("assert"):{
 // These are names unless an operand follows on the same line.
 int c=k(p+1);
 if(line(p+1))break;
 if(c=='a'?word(p+1)!=W("is"):c=='0'||c=='"'||c=='('||c=='['||c=='{'||c=='!'||c=='~'||(c=='$'&&quoting)||(c=='.'||c=='-'?!adjacent(p):false))return control(w);
 break;}
 case W("std"):
 if(int j=system())return j;
 break;
 case W("_"):case W("let"):case W("else"):case W("in"):case W("mut"):fail(3,p);return 0;
 }
 p++;
 int next=at('<')?typesAhead():0;
 if(next=='('){int l=typeList();expect('(');return add(Call,x,parseList(')'),-1-l);}
 if(next){p=x;int ty=type();return add(TypeName,x,ty);}
 // Only with_timeout may have its parenthesis on the next line, see grouped().
 bool split=t[x].len==12&&at('(')&&cons&&!quoting&&k(t[p].mate+1)=='{'&&eq(x,"with_timeout");
 if((split||!line(p))&&take('('))return add(Call,x,parseList(')'));
 return add(Var,x);}
// Adds the names of a dotted expression to q. False when it is anything else. Out of line for the same reason
// as Cursor::dottedPath.
D __noinline__ bool dotted(Parser&c,int j,Path&q,int&depth){
 int names[16];
#pragma unroll 1
 for(;depth<16;j=c.node(j).a){
 names[depth++]=c.node(j).pos;
 if(c.node(j).op==Var){
#pragma unroll 1
 while(depth)q.add(c,names[--depth]);
 return true;}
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
 if(c.quoting&&(v.op==Splice||v.op==SpliceField||(l&&c.node(l).op==SpliceList))){
 if(base)c.fail(3,v.pos);return c.add(QuoteRecord,v.pos,j,l);}
 if(v.op==Member){
 // name.Type { } builds a struct of another namespace, Enum.Variant { } a variant.
 Path q;int depth=0,decl=-1;
 if(dotted(c,v.a,q,depth))decl=q.find(c,v.pos);
 if(decl>=0&&c.d[decl].tag==Struct){if(!base&&c.d[decl].fieldDefaults)l=c.defaults(decl,l);return c.add(Build,v.pos,l,base,Named+decl);}
 if(base)c.fail(3,v.pos);return c.add(Variant,v.pos,l,2,v.a);}
 if(!base){
 int ty=v.op==TypeName?v.a:0,decl=ty?(c.types.kind(ty)==Instance?c.types.a(ty)-Named:ty>=Named&&ty<Open?ty-Named:-1):c.find(v.pos);
 if(decl>=0&&c.d[decl].tag==Struct&&c.d[decl].fieldDefaults)l=c.defaults(decl,l);}
 return c.add(Build,v.pos,l,base,v.op==TypeName?v.a:0);}
// After j.name comes a list of type arguments. Not in parseOper(), whose frame every nested expression pays for.
D __noinline__ int Parser::typed(int j,int name,int next){ // next: what typeArgs() found behind the list
 // The receiver is in no list, so its next holds the type arguments written after the name.
 if(next=='('){j=asks(j,name);int l=typeList();expect('(');node(j).next=l;return add(Call,name,parseList(')'),j);}
 // a.b.Name<T> before .Variant, .function or { is a type, like Name<T> alone. Parentheses would
 // leave more than two tokens for a part.
 int z=j,parts=1;while(node(z).op==Member){z=node(z).a;parts++;}
 int from=node(z).pos;
 // Enum.Variant<T> with nothing behind it: the arguments are those of the enum.
 if(next!='.'&&next!='{'){int l=typeList();node(j).next=l;return add(Variant,name,0,0,j);}
 if(node(z).op!=Var||from+2*parts!=name){fail(3,p);return j;}
 p=from;int ty=type();return add(TypeName,from,ty);}
// all { .. }, race { .. }, race_ok { .. } or with_timeout(duration) { .. }, whose brace is at p, once j was read
// as a name or a call, or 0. These words are ordinary names elsewhere, so only a brace behind an operand asks for them, and no other
// expression pays, in time or in stack.
D __noinline__ int Parser::grouped(int j){
 const Node v=node(j);int x=v.pos;
 if(quoting||x>=p)return 0;
 if(v.op==Var&&x==p-1&&(eq(x,"all")||eq(x,"race")||eq(x,"race_ok"))){if(j==f->nn)f->nn--;p=x;return taskGroup();}
 if(v.op!=Call||v.b||k(x+1)!='('||t[x+1].mate!=p-1||!eq(x,"with_timeout"))return 0;
 // One duration, without a label, mut or a comma.
 if(!v.a||node(v.a).next||node(v.a).op==Mut||k(p-2)==','||(k(x+2)=='a'&&k(x+3)==':')){fail(3,x+2);return 0;}
 node(j).op=Empty;node(j).a=0;
 return add(TaskTimeout,x,v.a,block());}
D __noinline__ int Parser::parseOper(int minp){
 if(r->error||++depth>200||stackLow(top)){fail(8,p);return 0;}
 // A single ordinary text token needs the same Part as quoted(), with no list or indentation work.
 int j,first=k(p),after=k(p+1);
 if(first=='0')j=add(Literal,p++);
 else if(first=='"'&&after==Text&&k(p+2)=='"'&&t[p].len==1&&s[t[p].pos]=='"'){j=add(Part,p+1);p+=3;}
 else if(first=='a'&&!word(p)&&after!='('&&after!='<')j=add(Var,p++);
 else if(first=='a'&&!word(p)&&after=='('&&!line(p+1)){int x=p;p+=2;j=add(Call,x,parseList(')'));}
 else j=parsePrim();
 if(j==PendingBlock)j=block();
 while(!r->error){
 int y=p,c=k(p);
 if(c=='.'){
 if(arm())break;
 p++;
 if(at('$')&&quoting){int z=p++;j=add(SpliceField,z,j,spliceVal());continue;}
 if(at('0')){j=add(Member,p++,j);continue;}
 int name=expect('a');
 if(at('<'))if(int next=typeArgs()){j=typed(j,name,next);continue;}
 if(!line(p)&&take('(')){j=asks(j,name);j=add(Call,name,parseList(')'),j);}
 else j=add(Member,name,j);
 continue;}
 if(c=='?'){if(k(p+1)=='?'&&adjacent(p))break;p++;j=add(Propagate,y,j);continue;}
 if(c!='['&&c!='('&&c!='{'){
 if(c==':'&&quoting&&k(p+1)==':'&&k(p+2)=='<'){int ta=quoteTypeArgs();expect('(');j=add(CallOf,y,j,parseList(')'),ta);continue;}
 break;}
 // Not behind a name in upper case: that is a record, and there are many of them.
 if(c=='{'&&cons&&!upper(p-1))if(int all=grouped(j)){j=all;continue;}
 if(line(p))break;
 if(c=='('){p++;j=add(CallOf,y,j,parseList(')'));continue;}
 if(c=='['){
 p++;bool closed=false;int lo=at(Range)?0:open(Coalesce);
 if(range(closed)){
 int hi=at(']')?0:open(Coalesce);
 if(closed){if(!hi)fail(3,p);hi=inclusive(y,hi);}
 j=add(Range,y,j,lo,hi);
 }else j=add(Index,y,j,lo);
 expect(']');continue;}
 int op=node(j).op;
 if(op!=Var&&op!=Member&&op!=TypeName&&(!quoting||(op!=Splice&&op!=SpliceField)))break;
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
 op=divisor(op,false);int b=expr(op==Default?pr:pr+1);j=add(op,y,j,b);}
 if(minp==Full&&!r->error){
 int y=p;bool closed;
 if(at(Range)&&!line(p)&&range(closed)){
 int b=expr(Coalesce);j=add(Span,y,j,b,closed);if(at(Range))fail(3,p);}
 else if(store){
 p+=width;op=divisor(op,true);int v=expr();
 if(node(j).op!=Var){
 j=placeOf(j,op);
 if(node(j).op!=Var){depth--;return add(Set,y,j,v,op=='='?0:op);}}
 int place=node(j).pos;maybeWrites(place);if(op!='=')v=add(op,y,j,v);j=add(Assign,place,v);}}
 depth--;return j;}
// Layout and type-id edges borrow IR until resolve. The first 2*generics words hold
// incoming list heads ([0..generics-1] for layouts, [generics..2*generics-1] for typeIds).
// Two subsequent words per forwarded argument.
// The type parameters a type's layout depends on. Those behind a buf or slice do
// not count. Of an enum the layout is unknown, so lowering refuses it.
D __noinline__ unsigned layoutParams(Parser&c,int ty){
 int work[16],n=1,fuel=64;unsigned mask=0;work[0]=ty;
 while(n){
 if(!fuel--)return 0;
 ty=work[--n];
 if(ty>=Param&&ty<Param+MaxFields){mask|=1u<<(ty-Param);continue;}
 int kind=c.types.kind(ty);
 if(kind==ArrayOf)work[n++]=c.types.a(ty);
 else if(kind==TupleOf)for(int q=c.types.a(ty);q;q=c.types.b(q)){if(n==16)return 0;work[n++]=c.types.a(q);}
 else if(kind==Instance){
 int record=c.types.a(ty)-Named;
 if(unsigned(record)>=unsigned(c.r->nf))continue;
 Decl&d=c.d[record];if(d.tag!=Struct)continue;
 int*args=c.f->pc+MaxFields,k=0;
 for(int q=c.types.b(ty);q&&k<MaxFields;q=c.types.b(q))args[k++]=c.types.a(q);
 while(k<MaxFields)args[k++]=0;
 for(int j=0;j<d.count;j++){
 int part=d.types[j];if(part<Composite&&!(part>=Param&&part<Param+MaxFields))continue;
 if(n==16)return 0;
 work[n++]=c.types.subst(part,args);}}}
 return mask;}
// The type parameters that ty mentions anywhere. All of them are part of its type id, also one that no field uses.
D __noinline__ unsigned mentioned(Parser&c,int ty,int level=0){
 if(ty>=Param&&ty<Param+MaxFields)return 1u<<(ty-Param);
 if(ty<Composite||level>16)return 0;
 int kind=c.types.kind(ty);
 return mentioned(c,c.types.a(ty),level+1)|(kind==ArrayOf||kind==SimdOf?0:mentioned(c,c.types.b(ty),level+1));}
// A call gives parameter `slot` of function id a composed type. If id asks for the id of its parameter, the caller
// has to know those of the parameters in ty.
D __noinline__ void typeIdLink(Parser&c,int caller,int&edge,unsigned&tidMask,int id,int slot,int ty,int pos){
 Decl&target=c.d[id];if(slot>=target.generics||target.owner>=0||target.intrinsic)return;
 if(id<c.base&&!(target.typeIds>>slot&1))return;
 unsigned bits=mentioned(c,ty)&((1u<<c.d[caller].generics)-1);
 if(id<c.base){tidMask|=bits;return;}
 if(!bits||c.Job::f[id].ops<2*target.generics)return;
 for(;bits;bits&=bits-1){
 if(edge+1>c.f->ops){shortBody(c.r,c.t[pos].pos);return;}
 Op&link=c.f->ir[edge];link.a=__ffs(bits)-1;
 link.val=atomicExch(&c.Job::f[id].ir[target.generics+slot].val,U(caller)<<32|unsigned(edge));
 edge++;}}
D void layoutLink(Parser&c,int caller,int&edge,unsigned&mask,unsigned&tidMask,int id,int slot,int ty,int pos,bool ofImpl=false){
 bool bare=ty>=Param&&ty<Param+MaxFields;int wrapper=bare?0:ty;
 if(!bare&&ty>=Composite)typeIdLink(c,caller,edge,tidMask,id,slot,ty,pos);
 if(!bare){int kind=c.types.kind(ty);if(kind!=ArrayOf&&kind!=TupleOf&&kind!=Instance)return;}
 unsigned bits=(bare?1u<<(ty-Param):layoutParams(c,ty))&((1u<<c.d[caller].generics)-1);
 if(!bits)return;
 Decl&target=c.d[id];if(slot>=target.generics||(target.owner>=0&&!ofImpl))return;
 if(target.intrinsic&&(!wrapper||(!c.eq(pos,"size_of")&&!c.eq(pos,"align_of"))))return;
 // The reverse list is scratch. Keep the forward direction for callers
 // supplying concrete types, including callers in a later request.
 Decl&from=c.d[caller];Members&links=from.labels;
 for(;bits;bits&=bits-1){
 ty=Param+__ffs(bits)-1;
 if(wrapper||(id<c.base&&(target.wrappedLayouts>>slot&1)))mask|=1u<<(16+ty-Param);
 int n=links[0];
 if(n>=0&&n+3<MaxFields+from.end-from.begin){
 links[n+1]=target.intrinsic?-1:id;links[n+2]=slot*MaxFields+ty-Param;links[n+3]=wrapper;
 links[0]=n+3;}
 else links[0]=-1;
 if(target.intrinsic){mask|=1u<<(ty-Param);continue;}
 if(id<c.base){
 if(target.layouts>>slot&1)mask|=1u<<(ty-Param);
 if(!wrapper&&(target.typeIds>>slot&1))tidMask|=1u<<(ty-Param);
 continue;}
 if(c.Job::f[id].ops<2*target.generics)return;
 if(edge+(wrapper?1:2)>c.f->ops){shortBody(c.r,c.t[pos].pos);return;}
 Op&link=c.f->ir[edge];link.a=ty-Param;
 link.val=atomicExch(&c.Job::f[id].ir[slot].val,U(caller)<<32|unsigned(edge));
 edge++;
 if(!wrapper){
 Op&tlink=c.f->ir[edge];tlink.a=ty-Param;
 tlink.val=atomicExch(&c.Job::f[id].ir[target.generics+slot].val,U(caller)<<32|unsigned(edge));
 edge++;}}}
// Use the rest of pc as a name index. Each Let owns at least one node,
// and the probe stops even if every bucket has been used.
D int& layoutLocal(Parser&c,int x){
 int*table=c.f->pc+2*MaxFields;
 int n=c.f->nn;
 int k=Names::hash(c,x)%unsigned(n);
 for(int left=n;left&&table[k]&&!c.same(c.node(table[k]).pos,x);left--)
 if(++k==n)k=0;
 return table[k];}
// The type of a variable, as far as it is written down, or 0.
D int layoutPlace(Parser&c,const Decl&h,Node v){
 if(v.op!=Var)return 0;
 if(int local=layoutLocal(c,v.pos))return c.node(local).b?c.node(local).b:c.node(local).c; // c: see forwardedLayouts()
 for(int k=0;k<h.count;k++)if(c.same(v.pos,h.fields[k]))return h.types[k];
 return 0;}
// The type of field `name` of a record of type of, or 0.
D __noinline__ int layoutField(Parser&c,int of,int name){
 bool generic=c.types.kind(of)==Instance;
 if(!generic&&(of<Named||of>=Open))return 0;
 int record=(generic?c.types.a(of):of)-Named;
 if(unsigned(record)>=unsigned(c.r->nf)||c.d[record].tag!=Struct)return 0;
 Decl&d=c.d[record];int*args=c.f->pc+MaxFields;int n=0;
 for(int k=0;k<MaxFields;k++)args[k]=0;
 for(int q=generic?c.types.b(of):0;q&&n<MaxFields;q=c.types.b(q))args[n++]=c.types.a(q);
 for(int k=0;k<d.count;k++)if(c.same(name,d.fields[k]))return c.types.subst(d.types[k],args);
 return 0;}
// The method `name` of a value of type of, or -1.
D __noinline__ int layoutMethod(Parser&c,int of,int name){
 int kind=c.types.kind(of);
 if(kind==BufOf)return c.entry(name,0,StdBufSpace);
 if(kind!=Instance&&(of<Named||of>=Open))return -1;
 int decl=(kind==Instance?c.types.a(of):of)-Named;
 if(unsigned(decl)>=unsigned(c.r->nf))return -1;
 int id=c.entry(c.d[decl].name,name,c.d[decl].space);
 return id<0&&c.home!=c.d[decl].space&&!c.dottedType(decl)?c.entry(c.d[decl].name,name,c.home):id;}
// What a call without a receiver calls, or -1. Apart, so that its path is not on the stack of layoutArg.
D __noinline__ int layoutCallee(Parser&c,const Decl&h,Node v){
 if(v.b<=0)return c.find(v.pos);
 Path q;int depth=0;
 if(!dotted(c,v.b,q,depth))return -1;
 Node u=c.node(v.b);while(u.op==Member)u=c.node(u.a);
 if(layoutLocal(c,u.pos))return -1; // a local whose type is not known
 for(int k=0;k<h.count;k++)if(c.same(u.pos,h.fields[k]))return -1;
 return q.find(c,v.pos);}
// The same for an argument, which may also be a record by its name, or a call: a.view_of().eq(..), R.open(..)?.go(..).
D __noinline__ int layoutArg(Parser&c,const Decl&h,int j,int level=0){
 if(!j||level>16)return 0;
 Node v=c.node(j);
 if(v.op==Mut||v.op==Move||v.op==Propagate)return layoutArg(c,h,v.a,level+1);
 if(v.op==Member)return layoutField(c,layoutArg(c,h,v.a,level+1),v.pos);
 if(v.op==Build){
 int of=v.c>0?v.c:v.c?-1:c.find(v.pos)+Named;
 if(of>=Composite)return of;
 return of>=Named&&of<Open&&of-Named<c.r->nf&&c.d[of-Named].tag==Struct&&!c.d[of-Named].generics?of:0;}
 if(v.op!=Call)return layoutPlace(c,h,v);
 if(v.b==-1)return 0;
 int list=v.b<-1?-1-v.b:v.b>0?c.node(v.b).next:0;
 int of=v.b>0?layoutArg(c,h,v.b,level+1):0,id=of?layoutMethod(c,of,v.pos):layoutCallee(c,h,v);
 if(id<0||c.d[id].tag!=Fn)return 0;
 Decl&d=c.d[id];
 if(!d.generics&&!of)return d.ret;
 int*args=c.f->pc+MaxFields,n=0;
 for(int k=0;k<MaxFields;k++)args[k]=0;
 for(;list&&n<d.generics;list=c.node(list).next)args[n++]=c.node(list).a;
 if(of&&(!d.count||!c.types.unify(d.types[0],of,args)))return 0;
 for(int k=0;k<d.generics;k++)if(!args[k])return 0; // an open parameter of the callee is none of the caller
 return c.types.subst(d.ret,args);}
// Only retained library declarations have final masks. In this package
// a callee can still acquire hidden arguments through spreadLayouts.
D __noinline__ int namespaceLayoutTarget(Parser&c,Node v){
 Path q;int depth=0;
 if(!dotted(c,v.b,q,depth))return -1;
 int id=q.find(c,v.pos);
 if(id>=0&&id<c.base&&!(c.d[id].layouts|c.d[id].wrappedLayouts|c.d[id].typeIds))return -1;
 return id;}
// A room for implOf() in ir, behind the edges recorded so far: no other worker looks there. Null if the body is too short for it.
D Room*matching(Parser&c,int edge,int pos){
 if(edge+int(sizeof(Room)/sizeof(Op))<=c.f->ops)return reinterpret_cast<Room*>(c.f->ir+edge);
 shortBody(c.r,c.t[pos].pos);return nullptr;}
static_assert(sizeof(Room)%sizeof(Op)==0);
// A call of an operation of `trait` on a buf or a generic type reaches the impl, which may ask for the size of its type
// parameters. What an impl of this request asks for is not known before spreadLayouts, so each of its operations gets an edge.
D __noinline__ void implLayouts(Parser&c,int caller,int&edge,unsigned&mask,unsigned&tidMask,int trait,int ty,int pos){
 int kind=c.types.kind(ty);if(kind!=BufOf&&kind!=Instance)return;
 Room*room=matching(c,edge,pos);if(!room)return;
 int impl=implOf<false>(c,trait,ty,room);if(impl<0)return;
 Decl&d=c.d[impl];if(impl<c.base&&!(d.layouts|d.wrappedLayouts|d.typeIds))return;
 int*args=c.f->pc;for(int k=0;k<MaxFields;k++)args[k]=0;
 if(!c.types.unify(d.types[0],ty,args))return;
 for(int k=0;k<d.generics;k++)if(args[k]){
 if(impl<c.base)layoutLink(c,caller,edge,mask,tidMask,impl,k,args[k],pos);
 else for(int j=1;j<=d.ops;j++)layoutLink(c,caller,edge,mask,tidMask,impl+j,k,args[k],pos,true);}}
// The trait of a call like std.Eq.eq(a, b), or -1. Its operations are not in the table of names.
D __noinline__ int calledTrait(Parser&c,Node v){
 Node u=c.node(v.b);int id;
 if(u.op==Var)id=c.find(u.pos);
 else{
 Path q;int depth=0;
 if(u.op!=Member||!dotted(c,u.a,q,depth))return -1;
 id=q.find(c,u.pos);}
 return id>=0&&c.d[id].tag==Trait&&operation(c,id,v.pos)>=0?id:-1;}
// want: the type that is expected of the call, or 0. Then only what the arguments leave open is linked.
D __noinline__ void inferredLayouts(Parser&c,int caller,int&edge,unsigned&mask,unsigned&tidMask,Node v,int want=0){
 Decl&h=c.d[caller];int id=-1,receiver=0;
 if(v.b>0){
 receiver=layoutArg(c,h,v.b);
 // A dotted prefix may be a namespace rather than an argument. Infer
 // from the written arguments just as for an unqualified call, so e.g.
 // std.json.encode(value) can forward the caller's type ID to same_type.
 if(!receiver&&(v.a||want)){
 int trait=calledTrait(c,v);
 if(trait>=0){
 int of=want?c.d[operation(c,trait,v.pos)].ret==SelfType?want:0:layoutArg(c,h,v.a);
 if(of)implLayouts(c,caller,edge,mask,tidMask,trait,of,v.pos);
 return;}
 id=namespaceLayoutTarget(c,v);}
 else if(c.types.kind(receiver)==Instance||(receiver>=Named&&receiver<Open))id=layoutMethod(c,receiver,v.pos);
 else if(c.types.elem(receiver)){
 id=c.entry(v.pos,0,StdSliceSpace);
 if(id>=0&&c.d[id].tag==Fn)
 layoutLink(c,caller,edge,mask,tidMask,id,0,c.types.elem(receiver),v.pos);
 return;}}
 else if(v.a||want)id=c.find(v.pos);
 if(want&&receiver&&id<0)return;
 if(id<0&&receiver){ // no method of the type: a trait operation
 int trait=c.eq(v.pos,"eq")?EqTrait:c.eq(v.pos,"cmp")?OrdTrait:-1;
 // Unlike Eq and Ord, Hash has no fixed prelude index. Resolve the
 // method as in Lower::traitMethod, only for a retained generic impl.
 if(trait<0&&c.base&&!v.a&&c.eq(v.pos,"hash")&&c.types.kind(receiver)==Instance){
 Room*room=matching(c,edge,v.pos);if(!room)return;
 int sig=implOperation<false>(c,receiver,v.pos,room);
 if(sig>=0&&sig<c.base)trait=c.d[sig].owner;}
 if(trait>=0)implLayouts(c,caller,edge,mask,tidMask,trait,receiver,v.pos);
 return;}
 if(id<0||c.d[id].tag!=Fn||!c.d[id].generics)return;
 Decl&d=c.d[id];int*args=c.f->pc;int n=0;
 for(int k=0;k<MaxFields;k++)args[k]=0;
 if(receiver&&(!d.count||!c.types.unify(d.types[n++],receiver,args)))return;
 for(int j=v.a;j&&n<d.count;j=c.node(j).next,n++){
  int ty=layoutArg(c,h,j),*old=c.f->pc+MaxFields; // layoutArg() is done with that span
  if(!ty||(c.types.isSlice(d.types[n])&&!c.types.isSlice(ty)))continue; // a Vec or an array is lent as a slice
 for(int k=0;k<d.generics;k++)old[k]=args[k];
 // One that does not fit says nothing here, but the others still do. Lowering checks the call.
 if(!c.types.unify(d.types[n],ty,args))for(int k=0;k<d.generics;k++)args[k]=old[k];}
 unsigned known=0;
 if(want){
 for(int k=0;k<d.generics;k++)known|=unsigned(args[k]!=0)<<k;
 if(!c.types.unify(d.ret,want,args))return;}
 for(int k=0;k<d.generics;k++)if(args[k]&&!(known>>k&1))layoutLink(c,caller,edge,mask,tidMask,id,k,args[k],v.pos);}
// The calls in the value j whose type parameters only the type expected of j tells. What does not fit in work is left
// out, and lowering then reports the call.
D __noinline__ void expectedLayouts(Parser&c,int caller,int&edge,unsigned&mask,unsigned&tidMask,int j,int ty){
 constexpr int Room=12;
 int work[Room][2],n=0;
 auto later=[&](int node,int of){if(node&&of>=Param&&n<Room){work[n][0]=node;work[n++][1]=of;}};
 later(j,ty);
 while(n&&!c.r->error){
 Node v=c.node(work[--n][0]);ty=work[n][1];
 switch(v.op){
 case Propagate:case Move:later(v.a,ty);break;
 case Contract:later(v.b,ty);break;
 case Try:later(v.a,ty);for(int q=v.b;q;q=c.node(q).next)later(c.node(q).a,ty);break;
 case Block:{int q=v.a;while(q&&c.node(q).next)q=c.node(q).next;later(q,ty);break;}
 case If:later(v.b,ty);later(v.c,ty);break;
 case Match:for(int q=v.b;q;q=c.node(q).next)later(c.node(q).a,ty);break;
 case Call:
 if(v.b==-1||(v.b<-1?-1-v.b:v.b>0?c.node(v.b).next:0))break; // written out
 inferredLayouts(c,caller,edge,mask,tidMask,v,ty);break;
 case Build:{
 int of=v.c,named=of?-1:c.find(v.pos); // a plain name is looked up by lowering
 if(!of){if(named<0)break;of=Named+named;}
 if(of==-1||(c.types.kind(ty)==Instance&&c.types.a(ty)==of))of=ty;
 bool generic=c.types.kind(of)==Instance;
 int record=(generic?c.types.a(of):of)-Named;
 if(unsigned(record)>=unsigned(c.r->nf)||c.d[record].tag!=Struct||(!generic&&c.d[record].generics))break;
 Decl&d=c.d[record];int*args=c.f->pc+MaxFields,k=0;
 for(int q=generic?c.types.b(of):0;q&&k<MaxFields;q=c.types.b(q))args[k++]=c.types.a(q);
 while(k<MaxFields)args[k++]=0;
 for(int q=v.a;q;q=c.node(q).next){
 if(c.node(q).op!=Member)continue;
 for(int i=0;i<d.count;i++)if(c.same(c.node(q).pos,d.fields[i])){later(c.node(q).a,c.types.subst(d.types[i],args));break;}}
 break;}
 default:break;}}}
// let W { r, k } = w: each name has the type of its field. It waits in c, as for a `let`.
D __noinline__ void layoutPattern(Parser&c,Node v){
 int record=c.find(v.pos);
 if(record<0||c.d[record].tag!=Struct||c.d[record].generics)return;
 Decl&d=c.d[record];
 for(int j=v.a;j;j=c.node(j).next){
 Node&field=c.node(j);if(field.a)continue;
 for(int k=0;k<d.count;k++)if(c.same(field.pos,d.fields[k])){
 field.c=d.types[k];layoutLocal(c,field.pos)=j;break;}}}
// Keep reverse edges from a formal to each explicit type parameter
// forwarded to it. Retained declarations already have their final masks.
D __noinline__ void forwardedLayouts(Parser&c,const Decl&h,int caller){
 // During parse the first two spans of pc are scratch for call and field inference.
 if(c.f->ops<6*h.generics||c.f->ops<2*MaxFields+c.f->nn){shortBody(c.r,c.t[h.name].pos);return;}
 unsigned mask=h.directLayouts,tidMask=h.directTypeIds;
 int edge=2*h.generics;
 for(int j=0;j<c.f->nn;j++)c.f->pc[2*MaxFields+j]=0;
 for(int i=1;i<=c.f->nn;i++){
 Node v=c.node(i);
 // Without a written type a local has that of its value, which is asked for here, while the names in it mean
 // what they do there. It waits in c, where resolve puts the local later.
 if(v.op==Let){if(!v.b)c.node(i).c=layoutArg(c,h,v.a);layoutLocal(c,v.pos)=i;
 if(v.b)expectedLayouts(c,caller,edge,mask,tidMask,v.a,v.b);
 continue;}
 if(v.op==Return){expectedLayouts(c,caller,edge,mask,tidMask,v.a,h.ret);continue;}
 if(v.op==PatStruct){layoutPattern(c,v);continue;}
 if(v.op==Eq||v.op==Ne||v.op=='<'||v.op=='>'||v.op==Le||v.op==Ge){
 if(int ty=layoutArg(c,h,v.a);ty>=Composite)implLayouts(c,caller,edge,mask,tidMask,v.op==Eq||v.op==Ne?EqTrait:OrdTrait,ty,v.pos);
 continue;}
 if(v.op!=Call||v.b==-1)continue;
 int list=v.b<-1?-1-v.b:v.b>0?c.node(v.b).next:0;
 if(!list&&v.b<=0&&!v.a)continue; // nothing to infer from
 if(!list){inferredLayouts(c,caller,edge,mask,tidMask,v);continue;}
 int of=v.b>0?layoutArg(c,h,v.b):0,id=of?layoutMethod(c,of,v.pos):layoutCallee(c,h,v);
 if(id<0||c.d[id].tag!=Fn)continue;
 Decl&target=c.d[id];
 if(target.owner>=0)continue;
 for(int slot=0;list&&slot<target.generics;list=c.node(list).next,slot++){
 layoutLink(c,caller,edge,mask,tidMask,id,slot,c.node(list).a,v.pos);}}
 expectedLayouts(c,caller,edge,mask,tidMask,c.f->root,h.ret);
 for(int i=1;i<=c.f->nn;i++)if(c.node(i).op==Let||c.node(i).op==PatField)c.node(i).c=0;
 c.d[caller].layouts=mask;c.d[caller].wrappedLayouts=mask>>16;c.d[caller].typeIds=tidMask;
 c.f->ir[0].op=mask;c.f->ir[0].a=tidMask;}
// ir[0].op propagates layouts (low 16) and wrappedLayouts (high 16);
// ir[0].a propagates typeIds on its own reverse-list heads [generics..2*generics-1].
// Each (function, parameter, property) is claimed once. Its two pc words
// hold the previous stack entry, leaving all walks' edges immutable.
KERNEL void spreadLayouts(Job g){
 INDEX+g.base;if(i>=g.r->nf||g.r->error)return;
 unsigned seed=g.d[i].layouts|(unsigned(g.d[i].wrappedLayouts)<<16);
 for(;seed;seed&=seed-1){
 int index=__ffs(seed)-1,shift=index&16;
 U stack=0,edge=g.f[i].ir[index&15].val;
 for(;;){
 while(edge){
 int id=edge>>32;Function&f=g.f[id];Op&link=f.ir[unsigned(edge)];
 int slot=link.a;edge=link.val;unsigned bit=1u<<(slot+shift);
 if(!(atomicOr(&f.ir[0].op,int(bit))&bit)){
 int*prev=f.pc+6*slot+(shift>>3);
 prev[0]=int(stack);prev[1]=int(stack>>32);
 stack=U(id)<<32|unsigned(slot+1);}}
 if(!stack)break;
 Function&f=g.f[stack>>32];int slot=unsigned(stack)-1;
 int*prev=f.pc+6*slot+(shift>>3);
 stack=U(unsigned(prev[1]))<<32|unsigned(prev[0]);edge=f.ir[slot].val;}}
 unsigned tseed=g.d[i].typeIds;
 for(;tseed;tseed&=tseed-1){
 int s=__ffs(tseed)-1;
 U stack=0,edge=g.f[i].ir[g.d[i].generics+s].val;
 for(;;){
 while(edge){
 int id=edge>>32;Function&f=g.f[id];Op&link=f.ir[unsigned(edge)];
 int slot=link.a;edge=link.val;unsigned bit=1u<<slot;
 if(!(atomicOr(&f.ir[0].a,int(bit))&bit)){
 int*prev=f.pc+6*slot+4;
 prev[0]=int(stack);prev[1]=int(stack>>32);
 stack=U(id)<<32|unsigned(slot+1);}}
 if(!stack)break;
 int cur=stack>>32;Function&f=g.f[cur];int slot=unsigned(stack)-1;
 int*prev=f.pc+6*slot+4;
 stack=U(unsigned(prev[1]))<<32|unsigned(prev[0]);edge=f.ir[g.d[cur].generics+slot].val;}}}
KERNEL void publishLayouts(Job g){
 INDEX+g.base;if(i>=g.r->nf||g.r->error)return;
 Decl&d=g.d[i];
 if(d.tag==Fn&&d.generics&&(d.owner<0||g.d[d.owner].tag==Impl)&&!d.intrinsic&&!d.failure&&g.f[i].root){
 unsigned mask=g.f[i].ir[0].op;
 d.layouts=mask;d.wrappedLayouts=mask>>16;d.typeIds=g.f[i].ir[0].a;}
 else if(d.tag==Impl&&d.generics&&!d.failure){
 unsigned m=0,tm=0;
 for(int j=i+1;j<g.r->nf&&g.d[j].owner==i;j++)if(!g.d[j].failure&&g.f[j].root){
 m|=g.f[j].ir[0].op;tm|=g.f[j].ir[0].a;}
 d.layouts=m;d.wrappedLayouts=m>>16;d.typeIds=tm;if(m>>16)d.labels[0]=-1;}}
#ifndef KERNELS_ELSEWHERE
inline void finishLayouts(Job g,int count){
 int blocks=(count+63)/64;
 spreadLayouts<<<blocks,64>>>(g);
 publishLayouts<<<blocks,64>>>(g);}
#endif
// Whether node q of a default can be copied by Lower::fetch.
D bool copied(Parser&c,int q){
 int op=c.node(q).op,a=c.node(q).a;
 if(op==Neg)return c.node(a).op==Literal;
 // Empty with a type in a is a typeList entry, not an expression.
 return (op==Empty&&a)||op==Literal||op==Var||op==Call||op==Member||op==Vector||op==Repeat||op==Build||op==Variant||op==Part||op==TypeName||op==Block;}
// Fails unless a default can end at c.p: a comma, the closing bracket or the line of the next field follows.
// skipValue looks for that line by its colon, so a field without one still lies behind the value here.
D __noinline__ void defaultEnd(Parser&c){
 if(c.at(',')||c.at(')')||c.at('}'))return;
 if(!c.line(c.p))c.fail(3,c.p);
 else if(!c.at('@')&&!c.eq(c.p,W("pub"))&&!c.eq(c.p,W("priv"))&&!(c.at('a')&&c.k(c.p+1)==':'))c.fail(3,c.p+c.at('a'));}
// Parses the default at c.p, which declaration i of the program has. Returns the last of its nodes.
// A default is a literal, constant, list, record, variant or call of a named function.
D __noinline__ int defaultValue(Parser&c,int i){
 int at=c.p,from=c.f->nn+1,value=c.open(),last=c.f->nn;
 defaultEnd(c);
 bool names=true,usable=true;
 for(int q=from;q<=last;q++){
 Node&n=c.node(q);int op=n.op;
 // A field expression inserted by defaults belongs to the struct, even
 // when the enclosing parameter belongs to another namespace. Each node
 // is visited once: skip spans already checked for inner record fields.
 if(op==Member&&n.b&&n.ty){
 for(int z=q-1;z>=n.ty;z--){
 Node&part=c.node(z);
 if(part.op==Member&&part.b&&part.ty){z=part.ty;continue;}
 if(part.op==Var||part.op==Call)part.ty=part.ty<0?~n.b:n.b;}}
 // Record path receivers while visiting their parents. The parser initializes
 // ty to zero and resolve needs it only after we have copied these defaults.
 // A named field is also a Member, but its name comes before its value.
 int child=op==Member?n.a:op==Call?n.b:0;
 if(child>=from&&child<q&&(op==Call||n.pos>c.node(child).pos))c.node(child).ty=~c.node(child).ty;
 if(op==Closure||op==Block)names=false; // these bind names of their own
 usable&=copied(c,q);}
 for(int q=from;q<=last;q++){
 Node&v=c.node(q);bool path=v.ty<0;int owner=path?~v.ty:v.ty;v.ty=0;
 if(!names||(v.op!=Var&&(v.op!=Call||v.b)))continue;
 if(owner)c.enter(owner-1);
 int f=c.find(v.pos);
 if(owner)c.enter(i);
 if(path)usable&=f<0||c.d[f].tag!=Const;
 else if(f<0)c.fail(10,v.pos);}
 if(!usable)c.fail(5,at);
 return c.add(Elsewhere,c.node(value).pos,value,i);}
// Moves all nodes read so far behind the function's own.
D void keepDefaults(Parser&c){
 int count=c.f->nn;c.f->nodes-=count;
 for(int q=count;q;q--)c.f->tree[c.f->nodes-1+q]=c.f->tree[q];
 c.f->nn=0;}
// Parses the defaults of a function or enum where they are written. Each use copies the nodes of the
// ones it needs, see Lower::fetch. They lie behind the function's own nodes: node q of them is
// tree[nodes-1+q], and links between them count from q=1. Each ends with an Elsewhere, and the next
// one starts behind it. params[i] of a function becomes minus the q of that Elsewhere.
D __noinline__ void checkDefaults(Parser&c,Decl&d){
 c.checkingDefaults=true;
 if(d.tag==Enum)for(int j=0;j<d.arity&&!c.r->error;j++){
 if(!d.labels[j])continue;
 c.p=d.labels[j]+1;c.expect(':');c.type();
 if(c.take('=')){int end=defaultValue(c,&d-c.d);if(!c.r->error)d.types[d.count+j]=end;}}
 else for(int j=0;j<d.count&&!c.r->error;j++)if(d.optional>>j&1){
 c.p=d.params[j];int end=defaultValue(c,&d-c.d);if(!c.r->error)d.params[j]=-end;}
 keepDefaults(c);c.p=d.body;c.checkingDefaults=false;}
// Fails for a name in nodes first.. of a default that names nothing. The default is written from token `from` to c.p.
// Nodes from elsewhere are the defaults of another struct, which checks its own.
D __noinline__ void knownNames(Parser&c,int first,int from){
 int last=c.f->nn;bool names=true;
 for(int q=first;q<=last;q++){
 Node&n=c.node(q);int child=n.op==Member?n.a:n.op==Call?n.b:0;
 if(n.op==Closure||n.op==Block)names=false; // these bind names of their own
 // The start of a path, as a namespace. In a record the name of a field comes before its value.
 if(child>=first&&child<q&&(n.op==Call||n.pos>c.node(child).pos))c.node(child).ty=-1;}
 for(int q=first;q<=last;q++){
 Node&n=c.node(q);bool path=n.ty<0;if(path)n.ty=0;
 if(names&&!path&&n.pos>=from&&n.pos<c.p&&(n.op==Var||(n.op==Call&&!n.b))&&c.find(n.pos)<0)c.fail(10,n.pos);}}
// The field defaults of a struct, kept in the same way. A written record reads them while it is parsed, see
// Parser::defaults. Named arguments get their record only from the callee, so resolve copies these, see
// optionFields. labels[j] is the last node of the default of field j, its Member, or 0 if it cannot be
// copied. An error here is none of the struct: it counts where the default is used.
D __noinline__ void fieldNodes(Parser&c,Decl&d){
 Report*outer=c.r,own=*outer;U unused=0;own.own=&unused;c.r=&own;
 for(int j=0;j<d.count;j++){
 if(!d.params[j])continue;
 int before=c.f->nn,from=d.params[j];c.p=from;c.cons=true;
 int value=c.open();
 // Bad syntax, a name that means nothing and what is left behind a whole value are errors of the struct, used or not.
 if(own.error==3||!own.error){
 c.r=outer;
 if(own.error)c.fail(3,c.p);else{defaultEnd(c);knownNames(c,before+1,from);}
 if(outer->error)break;
 c.r=&own;}
 bool good=true;
 for(int q=before+1;q<=c.f->nn&&good&&!own.error;q++)good=copied(c,q);
 int field=good&&!own.error?c.add(Member,d.fields[j],value,&d-c.d+1):0;
 if(!field){c.f->nn=before;c.depth=0;own.error=0;}
 d.labels[j]=field;}
 c.r=outer;keepDefaults(c);}
// Whether a value of this type must be consumed.
D __noinline__ bool owing(Job&g,int ty,int level=0){
 int kind=g.types.kind(ty);if(kind&&level>8)return true;
 if(kind==Instance||kind==TupleOf){
 for(int q=kind==Instance?g.types.b(ty):g.types.a(ty);q;q=g.types.b(q))if(owing(g,g.types.a(q),level+1))return true;
 if(kind==TupleOf)return false;
 ty=g.types.a(ty);}
 else if(kind==OptionOf||kind==ArrayOf||kind==ResultOf)return owing(g,g.types.a(ty),level+1)||(kind==ResultOf&&owing(g,g.types.b(ty),level+1));
 return ty>=Named&&ty<Open&&g.d[ty-Named].flags&Linear;}
// A Shared or Mutex that a layer holds needs no defer: unless a step takes it by move, it is released like one
// written right behind it. What is in it must not be linear.
D __noinline__ void releases(Parser&c,Decl&d,List&l,int name,int ty){
 if(!synced(c,ty))return;
 int i=&d-c.d,op=i+1;
 for(int q=d.body+1;q<d.end-1;q++){
 if(op<=i+d.ops&&q==c.d[op].name){q=c.d[op++].end-1;continue;}
 if(c.word(q)==W("move")&&c.same(q+1,name))return;}
 int decl=c.types.a(ty)-Named,of=c.types.a(c.types.b(ty));bool shared=c.eq(c.d[decl].name,"Shared");
 const char*how=shared?"release":"into_inner";
 if(shared&&of>=Composite&&c.types.kind(of)==Instance){
 Decl&v=c.d[c.types.a(of)-Named];
 if(synced(c,of)&&c.eq(v.name,"Mutex")){how="release_mutex";of=c.types.a(c.types.b(of));}
 else if(v.space==StdSyncSpace&&!v.member&&c.eq(v.name,"Atomic"))how="release_atomic";}
 if(owing(c,of))return;
 // The functions of a type mostly stand behind it.
 int n=c.r->nf,f=-1;
 for(int q=1;q<n&&f<0;q++){int j=(decl+q)%n;Decl&v=c.d[j];if(v.tag==Fn&&v.member&&v.space==StdSyncSpace&&c.eq(v.member,how)&&c.same(v.name,c.d[decl].name))f=j;}
 if(f<0)return;
 int of2=c.add(TypeName,name,decl+Named),arg=c.add(Move,name,c.add(Var,name));
 c.push(l,c.add(Defer,name,c.add(Call,c.d[f].member,arg,of2)));}
// Whether step e of a layer, whose nodes start at from, is made of what Blood keeps of one: closed data as in a
// default, and calls by name. Which names it may use is for Lower::sees.
D __noinline__ bool plainStep(Parser&c,int from,int e){
 for(int q=from;q<=e;q++){
 Node&n=c.node(q);int op=n.op,of=0;
 if(op==Block){if(!n.a||c.node(n.a).next)return false;}
 else if(op!=Move&&op!=Mut&&op!=Empty&&!(op==CallOf&&c.node(n.a).op==Var)&&!copied(c,q))return false;
 if(op==Build&&n.b)return false; // the other fields of another record
 // No method or field of a value. A named field is also a Member, but its name comes before its value.
 if(op==Call&&n.b>0)of=n.b;
 else if(op==Member&&n.pos>c.node(n.a).pos)of=n.a;
 while(of&&c.node(of).op==Member)of=c.node(of).a;
 if(!of||c.node(of).op==TypeName||c.node(of).op==Empty)continue;
 if(c.node(of).op!=Var)return false;
 int f=c.find(c.node(of).pos);if(f>=0&&c.d[f].tag==Const)return false;}
 return true;}
// The steps of a layer: every let, defer and errdefer in its braces. Between them are only operations, which other workers
// parse, so this takes them as a whole.
D __noinline__ void layerState(Parser&c,Decl&d,List&l){
 int i=&d-c.d,q=i+1;c.p=d.body+1;
 for(int j=0;j<d.count;j++)if(d.moves>>j&1)releases(c,d,l,d.fields[j],d.types[j]);
 while(!c.r->error&&c.p<d.end-1){
 int w=c.word(c.p);
 if(w==W("let")||w==W("defer")||w==W("errdefer")){
 int from=c.f->nn+1,j=c.parseStmt(w),op=c.node(j).op;c.push(l,j);
 if(op!=Let&&op!=Defer)c.fail(3,c.node(j).pos);
 // A block around one expression is that expression. The others stay, and Lower::construct refuses them.
 for(int e=c.node(j).a;!c.r->error&&c.node(e).op==Block;e=c.node(j).a){
 int one=c.node(e).a,kind=one?c.node(one).op:Let;
 if(kind==Let||kind==LetPat||kind==Defer||c.node(one).next)break;
 c.node(j).a=one;c.node(e).op=Empty;c.node(e).a=0;}
 if(!c.r->error){
 int e=c.node(j).a;if(c.node(e).op==Propagate&&c.node(e).a)e=c.node(e).a;
 if(!plainStep(c,from,e))c.fail(5,c.node(j).pos);}
 if(op==Let&&!c.node(j).b)c.fail(3,c.node(j).pos); // its type must be written
 if(op==Let&&!c.r->error)releases(c,d,l,c.node(j).pos,c.node(j).b);
 if(op==Let)for(int z=i+1;z<c.r->nf&&c.d[z].owner==i;z++)if(c.same(c.d[z].name,c.node(j).pos))c.fail(7,c.node(j).pos);
 if(!c.take(';')&&!c.line(c.p)&&c.p<d.end-1)c.fail(3,c.p);
 continue;}
 if(q<c.r->nf&&c.d[q].owner==i&&(c.at('@')||w==W("fn")||w==W("pub")||w==W("priv"))){
 // The state parser skips operation bodies, but must check their prefixes.
 while(c.take('@')&&!c.r->error){
 int a=c.p;
 if(!c.at('a')||!(c.eq(a,"inline")||c.eq(a,"cold")||c.eq(a,"overflow")||
    c.eq(a,"budget")||c.eq(a,"todo")||c.eq(a,"target_feature"))){c.fail(3,a);return;}
 c.p++;if(c.at('(')&&!c.line(c.p))c.skip();}
 if(c.r->error)return;
 if(c.word(c.p)==W("pub")||c.word(c.p)==W("priv"))c.p++;
 if(!c.eq(c.p,W("fn"))){c.fail(3,c.p);return;}
 if(c.d[q].end<=c.p)return; // the operation has failed already, and the layer with it
 c.p=c.d[q++].end;continue;}
 // The other operations of the one service go to the layer outside, which needs must name. io stands for
 // services of std.sys, see Lower::construct.
 if(c.take(Range)){
 if(c.p<d.end-1)c.fail(3,c.p);
 if(d.arity!=1)c.fail(9,c.p-1);
 int z=0;while(z<d.needs&&d.need[z]!=d.params[0])z++;
 if(z==d.needs&&!d.io)c.fail(9,c.p-1);
 return;}
 c.fail(3,c.p);}}
// M.Key can also be spelled as a member declaration or the Key variant of M.
// Variant lists are complete only after signatures. Each has at most MaxMembers entries.
D __noinline__ int memberConflict(Job&g,int i){
 Decl&item=g.d[i];int x=item.member?item.member:item.name;
 if(!item.member&&!g.upper(x-2))return -1;
 g.enter(i);
 if(item.member){
 int id=g.entry(x,0,Names::extend(g,item.space,item.name));
 if(id>=g.base)return id;}
 int name=x-2,first=name;
 while(g.k(first-1)=='.'&&g.k(first-2)=='a')first-=2;
 U space=g.upper(first)?item.inside:0;
 for(;first<name;first+=2)space=Names::extend(g,space,first);
 int j=g.entry(name,0,space);
 if(j<g.base||g.d[j].tag!=Enum)return -1;
 return memberOf(g,g.d[j],x)<0?-1:j;}
KERNEL void __maxnreg__(64) parse(Job g,int part){
 // Out-of-line helpers need the address of a Job. They get a copy, so that g itself needs no place
 // on the stack beside the one in the Parser.
 INDEX+g.base;if(part==Main&&i==g.base)*(volatile bool*)&g.r->started=true;
 if(!g.mine(i,part))return;
 Report localReport;if(!g.worker(localReport,true,Parsing))return;
 localReport.special=~(i-g.base);
 Decl&d=g.d[i];if(g.keeps()){if(d.failure)return;localReport.own=&d.failure;}
 if(d.tag==Impl||d.member||((d.tag==Struct||d.tag==Enum)&&g.t[d.name-1].k=='.')){
 Job q=g;
 if(d.tag==Impl)conform(q,d,i);
 else if(memberConflict(q,i)>=0){g.fail(7,d.member?d.member:d.name);return;}}
 d.region=RegionNone;
 bool bare=d.tag==Struct?d.fieldDefaults:d.optional&&!d.code(); // a declaration alone, which can still have defaults
 if(!bare&&((d.tag!=Fn&&d.tag!=Test&&d.tag!=Const&&d.tag!=Refined&&!d.standard()&&d.tag!=Layer)||d.intrinsic))return;
 bool impl=d.owner>=0&&g.d[d.owner].tag==Impl;
 if(impl){Job q=g;conform(q,d,i);if(g.r->error)return;}
 else if(d.tag==Sig){if(!bare)d.home=d.owner;}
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
 Parser c{{g,d.body,&d},f,0};c.writers=g.r->shared->writers;c.enter(i);if(impl)c.self=g.d[d.owner].types[0];
 if(d.standard()&&g.d[d.owner].tag==Trait)c.self=SelfType;
 if(d.tag==Struct)fieldNodes(c,d);else if(d.optional)checkDefaults(c,d);
 if(bare){g.f[i].nodes=own.nodes;return;}
 if(d.tag==Layer&&!d.slot&&!d.cleans){List none;layerState(c,d,none);return;}
 // A target body has no native pool layout queries to forward.
 if(g.keeps()&&(taskMap(g,d)||taskNative(g,d)))return;
 if(d.tag==Fn)d.region=regionOf(c,d);
 if(d.ret>=Named&&(d.views>>ViewNamed||holds(c,d.ret,true)))d.views|=1ull<<ViewHeld;
 if(d.rules){
 // All rules come before the body in the tree. Its last brace is the body's.
 List l;c.p=d.rules;c.cons=false;
 while(!g.r->error&&c.p<d.body){
 int x=c.p,from=f->nn;
 if(c.eat(W("requires"))){int a=c.expr();c.ruled(from);c.push(l,c.add(Rule,x,a));continue;}
 if(!c.eat(W("ensures")))g.fail(3,c.p);
 int b;
 if(c.take('|')){x=c.expect('a');c.expect('|');b=c.expr();}
 else{c.expect('{');x=c.expect('a');c.expectFat();b=c.parseBody(x);}
 c.ruled(from);c.push(l,c.add(Rule,x,0,b));}
 if(c.p!=d.body)g.fail(3,c.p);
 c.cons=true;int body=c.block();f->root=c.add(Contract,d.body,l.head,body);
 }else if(d.tag==Layer){
 List l;layerState(c,d,l);
 f->root=c.add(Block,d.body,l.head);
 }else if(d.tag==Const||d.tag==Refined){f->root=c.expr();if(c.p!=d.end)g.fail(3,c.p);}
 else f->root=c.block();
 if(d.tag==Fn&&d.generics&&(d.owner<0||g.d[d.owner].tag==Impl)&&!g.r->error)forwardedLayouts(c,d,i);
 // Other parse workers read ir and ops while recording layout edges.
 g.f[i].nodes=own.nodes;g.f[i].nn=own.nn;g.f[i].root=own.root;}
