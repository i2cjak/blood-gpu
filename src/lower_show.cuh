#pragma once
// "${x}" of a type with a std.Show operation. The operation gets all of the text so far and may change
// it, so the text is a local that it appends to. Numbers, bool and str are shown in place, see show().
D int showTrait(Lower&l){
 if(!l.names.library())return -1;
 for(int level=0;level<l.names.levels();level++)
 for(unsigned p=Names::spelled("Show",4,StdSpace);;p++){
 int j=l.names.at(level,p);if(j<0)break;
 if(!l.d[j].member&&l.d[j].space==StdSpace&&l.d[j].tag==Trait&&l.eq(l.d[j].name,"Show"))return j;}
 return -1;}
// Appends a name or a fixed text to the text on the stack.
D void showName(Lower&l,int x){l.emit(Bytes,l.t[x].pos,U(l.t[x].len)|RawBytes);l.emit(Cat);}
D void showText(Lower&l,const char*z){l.fixed(z);l.emit(Cat);}
// The declaration that the dotted name from token q on means where item i stands. q becomes its last token.
D __noinline__ int pathFrom(Job&g,int i,int&q){
 U home=g.home;int reads=g.reads,last=0;g.enter(i);
 Path path,above;while(g.k(q+1)=='.'&&g.k(q+2)=='a'){above=path;last=q;path.add(g,q);q+=2;}
 int j=last&&g.upper(last)?above.find(g,last,q):path.find(g,q);
 g.home=home;g.reads=reads;return j;}
// Whether the type derives the Show of std. DeriveShow only says that the last word of a path is Show, and a
// linear type derives nothing.
D __noinline__ bool derivesShow(Lower&l,int decl,int trait){
 if(decl<0||(l.d[decl].flags&(DeriveShow|Linear))!=DeriveShow)return false;
 int at=l.d[decl].name;while(l.k(at-1)=='.')at-=2;
 at--;while(l.eq(at-1,W("pub"))||l.eq(at-1,W("priv")))at--;
 for(int p=attributesFrom(l,at);p<at;p++){
 if(l.k(p)!='@'||!l.eq(p+1,W("derive")))continue;
 for(int q=p+3,end=l.t[p+2].mate;q<end;q++)if(l.k(q)=='a'){
 int j=pathFrom(l,decl,q);if(j==trait&&l.eq(q,"Show"))return true;}}
 return false;}
// The function that a field of type ty names with @std.Show(show: f), or 0, or -1 for one that cannot be
// used. An attribute of another trait called Show says nothing about the text.
D __noinline__ int shownWith(Lower&l,int decl,int name,int ty){
 int at=name;while(l.eq(at-1,W("pub"))||l.eq(at-1,W("priv")))at--;
 for(int p=attributesFrom(l,at);p<at;p++){
 if(l.k(p)!='@')continue;
 int last=p+1,q=last;while(l.k(last+1)=='.')last+=2;
 if(!l.eq(last,"Show"))continue;
 int j=pathFrom(l,decl,q);if(j<0)return -1;
 if(j!=showTrait(l))continue;
 if(l.k(q+1)!='('||!l.eq(q+2,"show")||l.k(q+3)!=':'||l.k(q+4)!='a')return -1;
 q+=4;j=pathFrom(l,decl,q);if(j<0||l.k(q+1)!=')')return -1;
 Decl&f=l.d[j];
 return f.tag==Fn&&f.count==2&&f.types[0]==ty&&f.types[1]==Str&&f.muts==2&&!f.generics&&!f.needs&&!f.fallible&&!f.intrinsic?j:-1;}
 return 0;}
// Calls operation `with`, or that of the trait: text, value -> text. It gets the address of the text.
D __noinline__ void showCall(Lower&l,int ty,int x,int level,int trait,int with){
 int old=l.live,value=l.bind(-1,ty),text=l.bind(-1,Str);
 l.emit(Store,value);l.emit(Store,text);l.emit(Load,value);l.address(text);
 if(with)l.emit(Invoke,with,2);else l.apply(trait,0,ty,2,x,level);
 l.emit(Drop);l.emit(Load,text);l.live=old;}
// The fields of the struct in local id, or those of variant v of an enum.
D __noinline__ void showFields(Lower&l,int id,int decl,const int*args,int v,int x,int level){
 Decl&e=l.d[decl];int n=v<0?e.count:e.width(v);
 if(!n){if(v<0)showText(l," {}");return;}
 for(int j=0;j<n&&!l.r->error;j++){
 int name=v<0?e.fields[j]:e.labels[e.types[v]+j],own=v<0?e.types[j]:e.params[e.types[v]+j],with=name?shownWith(l,decl,name,own):0;
 if(with<0){l.fail(5,x);return;}
 showText(l,j?", ":" { ");
 if(name)showName(l,name);else{l.emit(Push,0,j);l.emit(Show,U64);l.emit(Cat);}
 showText(l,": ");
 l.emit(Load,id);l.emit(Field,j+(v>=0));
 if(with)showCall(l,own,x,level,0,with);else l.showInto(l.types.subst(l.under(own),args),x,level+1);}
 showText(l," }");}
constexpr int Showing=-2; // the name of the local that holds a value while its fields are shown
static_assert(Showing>=-Before); // an error may look at the token of any name
// Stack: text, value -> text. A type that contains itself has no end in line, so it is refused.
D __noinline__ void Lower::showInto(int ty,int x,int level){
 if(r->error)return;
 if(level>32||stackLow(top)){fail(8,x);return;}
 if(shown(ty)){show(ty,x);emit(Cat);return;}
 int trait=showTrait(*this),args[MaxFields]={},decl=nominal(ty,args);
 if(trait<0){fail(4,x);return;}
 if(param(ty)||implOf(*this,trait,ty)>=0){showCall(*this,ty,x,level,trait,0);return;}
 if(!derivesShow(*this,decl,trait)){fail(4,x);return;}
 for(int j=live-1;j>=0;j--){Local&v=h->locals[scope[j]];if(v.name==Showing&&v.ty==ty){fail(5,x);return;}}
 Decl&e=d[decl];int old=live,id=bind(Showing,ty);
 emit(Store,id);showName(*this,e.name);
 if(e.tag==Struct){showFields(*this,id,decl,args,-1,x,level);live=old;return;}
 showText(*this,".");
 int end=-1;
 for(int v=0;v<e.count&&!r->error;v++){
 int next=-1;
 if(v+1<e.count){emit(Load,id);if(e.arity)emit(Field,0);emit(Push,0,v);emit(Eq,U64);next=emit(Zero);}
 showName(*this,e.fields[v]);showFields(*this,id,decl,args,v,x,level);
 if(next>=0){end=emit(Jump,end);patch(next);}}
 patchChain(end);live=old;}
// A piece "${..}" of a text, whose value of type ty is on the stack, and no number, bool or str. Unless it is
// the first, the text before it is on the stack as well.
D __noinline__ void Lower::showPiece(Node&v,int ty,bool first){
 int x=v.pos,from=v.a;while(node(from).op==Member||node(from).op==Index)from=node(from).a;
 bool named=node(from).op==Var;
 // Showing a linear value does not use it up, so it needs a name. No type of std takes one inside.
 int kind=types.kind(ty);bool inside=kind&&kind!=Instance&&linear(ty);
 if(kind==TupleOf)for(int q=types.a(ty);q;q=types.b(q))inside|=linear(types.a(q));
 if(inside||(!named&&linear(ty))){fail(17,x);return;}
 if(loose(ty)){show(ty,x);if(!first)emit(Cat);return;}
 if(first){int value=bind(-1,ty);emit(Store,value);fixed("");emit(Load,value);live--;}
 showInto(ty,x);}
// Text without a hole that follows other text, which is on the stack. It may have $names.
D __noinline__ void Lower::joinPart(Node&v){
 bool joined=false;part(v,&joined);v.ty=Str;if(!joined)emit(Cat);}
// The dictionary of Show for a type that derives it: the operation, in line.
D __noinline__ void showOperation(Lower&l,int ty,int x,int level){
 int skip=l.emit(Jump),entry=l.h->no,old=l.live;
 Thunk here{0,l.live,Unit,false,false,l.thunk};l.thunk=&here;
 here.save=l.bind(-1,U64);int first=l.bind(-1,ty),text=l.bind(-1,Str);l.h->locals[text].ref=ByAddress;
 l.emit(EnterClosure,here.save,U(unsigned(first))|U(2)<<32|OwnFrame);
 l.address(text);l.load(text);l.emit(Load,first);l.showInto(ty,x,level+1);l.emit(StoreInd,Str);l.emit(Push);
 l.leave();l.thunk=here.outer;l.live=old;l.patch(skip);
 l.emit(CodeAddr,entry);l.emit(Pack,1);}
