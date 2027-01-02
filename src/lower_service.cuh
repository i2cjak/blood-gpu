#pragma once
// A provider is one word: a record [code of each operation in service order, state]. The state is
// a record [providers the layer needs, layer parameters, lets], absent when the layer has none.
// An operation receives its provider as the last argument and reads its state through it.
// Providers in scope are hidden locals whose type names the service.
D bool Lower::provider(int need){
 for(int j=live-1;j>=0;j--){
 Local&v=h->locals[scope[j]];
 if(v.name==-1&&v.ty==Named+need){emit(Load,reach(j));return true;}}
 // A default body gets the provider of its own service.
 if(self->tag==Sig&&self->owner==need){emit(Load,reach(self->inputs()-1));return true;}
 if(self->owner<0||self->tag!=Fn)return false;
 Decl&l=d[self->owner];
 for(int j=0;j<l.needs;j++)if(l.need[j]==need){
 emit(Load,reach(self->inputs()-1));emit(Field,d[self->home].ops);emit(Field,j);return true;}
 return false;}
D void Lower::authority(int need,int x){if(!provider(need))fail(9,x);}
// Loads the layer parameter or let spelled by these source bytes and returns its type, or 0. Callers
// look among the locals first, which shadow parameters.
D int Lower::state(int pos,int len){
 if(self->owner<0)return 0;
 Decl&l=d[self->owner];
 if(l.tag!=Layer)return 0;
 for(int j=l.count+l.slot-1;j>=0;j--){ // a let hides a parameter
 Token v=t[l.fields[j]];int q=0;
 if(v.len!=len)continue;
 while(q<len&&s[v.pos+q]==s[pos+q])q++;
 if(q<len)continue;
 if(j<l.count&&l.moves>>j&1&&l.slot&&!plainBits(l.types[j])){ // gone once a let has taken it
 Node*made=f[self->owner].tree;
 for(int z=made[f[self->owner].root].a;z;z=made[z].next){
 if(made[z].op!=Let)continue; // a cleanup runs after every operation
 int e=made[z].a;if(made[e].op==Propagate)e=made[e].a;
 bool call=made[e].op==Call;
 for(int m=call?made[e].a:e;m;m=call?made[m].next:0)
 if(made[m].op==Move&&made[made[m].a].op==Var&&same(made[made[m].a].pos,l.fields[j]))fail(4,self->name);}}
 emit(Load,reach(self->inputs()-1));emit(Field,d[self->home].ops);emit(Field,l.needs+j);return l.types[j];}
 return 0;}
// Whether a move of ty leaves the original usable.
D __noinline__ bool Lower::plainBits(int ty){
 int decl=nominal(ty);
 return decl>=0?d[decl].flags&Copied:ty!=Str&&!record(ty)&&types.kind(ty)!=BufOf;}
// Whether step e of a layer, whose nodes start at from, may see the constructor's parameters and the lets
// before it, which are all in scope here. Blood allows that to a parameter, and to one call of a function
// without type arguments, perhaps with a `?`, whose arguments are each a parameter, such a let or a closed
// value. A cleanup is always such a call.
D __noinline__ bool Lower::sees(int e,int from,U&moved,bool cleanup){
 auto slot=[&](int j){if(node(j).op==Move)j=node(j).a;return node(j).op==Var?seek(node(j).pos):-1;};
 auto take=[&](int j,int id){
 int x=node(j).pos;bool away=node(j).op==Move;
 if(id>=self->count){if(away&&!cleanup)fail(5,x);return;} // only a cleanup takes a let
 if(moved>>id&1||(away&&!(self->moves>>id&1)))fail(4,x);
 if(away&&!cleanup&&!plainBits(h->locals[id].ty))moved|=1ull<<id;};
 bool asked=node(e).op==Propagate&&node(e).a;if(asked)e=node(e).a;
 if(asked||cleanup){if(node(e).op!=Call){fail(5,node(e).pos);return false;}}
 else if(int id=slot(e);id>=0){if(id>=self->count)fail(5,node(e).pos);take(e,id);return true;}
 Node v=node(e);
 if(v.op!=Call||v.b<0||(v.b&&node(v.b).next))return false;
 if(v.b){int of=head(v.b);if(of==-2||(of>=0&&d[of].tag==Service))return false;}
 for(int z=v.a;z&&!r->error;z=node(z).next){
 if(node(z).op==Mut)fail(5,node(z).pos);
 if(int id=slot(z);id>=0)take(z,id);
 else for(int q=from;q<=z;q++)if(node(q).op==Var&&seek(node(q).pos)>=0){fail(5,node(q).pos);break;}
 from=z+1;}
 return true;}
// The body of a layer's constructor. Its arguments are the parameters, then the needed providers.
// A layer with a defer or errdefer takes two words more. Both are 0 to build it. To close it the first is the
// record of its state, or 1 if it has none, the second says whether an error leaves the provide, and all
// other arguments are unused. The state goes back into the locals, so each cleanup is compiled once.
D __noinline__ void Lower::construct(){
 int layer=self-d,held=self->needs+self->count+self->slot,env=-1,steps=self->slot||self->cleans?node(h->root).a:0;
 int names=live,from=1,state=names-2,close=-1;U moved=0;
 if(self->cleans){emit(Load,state);int fresh=emit(Zero);close=emit(Jump);patch(fresh);}
 // After lower, c is 1+the local of a let or of the action of a cleanup.
 auto action=[&](int z){return node(z).op==Defer;};
 // A let takes no block, and sees parameters, services and other lets only as sees() says.
 for(int z=steps;z&&!r->error;z=node(z).next){
 if(node(node(z).a).op==Block)fail(5,node(z).pos);
 live=names;for(int q=steps;q!=z;q=node(q).next)scope[live++]=node(q).c-1;
 if(!sees(node(z).a,from,moved,action(z))){
 if(action(z))fail(5,node(z).pos);
 live=0;for(int q=steps;q!=z;q=node(q).next)if(action(q))scope[live++]=node(q).c-1;}
 lower(z);if(action(z))node(z).c=h->nl;
 // A text with something in it is no closed value. The c of a Part starts the list of the names in it.
 for(;from<z&&!r->error;from++)if(node(from).op==Show||(node(from).op==Part&&node(from).c))fail(5,node(from).pos);
 from=z+1;
 emit(Drop);pending=0;
 for(int j=0;j<names;j++)scope[j]=j;}
 live=names;
 if(held){
 for(int j=0;j<self->needs;j++)emit(Load,self->count+j);
 for(int j=0;j<self->count;j++)emit(Load,j);
 for(int z=steps;z&&!r->error;z=node(z).next)if(!action(z))emit(Load,node(z).c-1);
 emit(Pack,held);env=bind(-1,U64);emit(Store,env);}
 int made=0,outer=0;while(outer<self->needs&&self->need[outer]!=self->params[0])outer++;
 for(int j=0;j<self->arity&&!r->error;j++){
 int s=self->params[j];
 for(int q=1;q<=d[s].ops;q++){
 int code=::operation(*this,layer,d[s+q].name);
 if(code>=0)made++;
 else if(self->rest&&!eq(d[s+q].name-2,"priv")){ // a default body is the business of the layer outside too, `priv fn` is not
 if(outer==self->needs){fail(5,self->name);return;} // a service of std.sys without a provider
 int skip=emit(Jump),entry=emit(Forward,d[s].ops,U(outer)<<32|unsigned(q-1));
 patch(skip);emit(CodeAddr,entry);continue;}
 else if(d[s+q].standard())code=s+q;else{fail(9,self->name);return;}
 emit(Address,code);}
 if(held)emit(Load,env);
 emit(Pack,d[s].ops+(held>0));}
 if(made!=self->ops)fail(9,self->name);
 if(self->arity>1)emit(Pack,self->arity);
 if(!self->cleans||r->error)return;
 leave();patch(close);
 int at=0;auto restore=[&](int id){emit(Load,state);emit(Field,at++);emit(Store,id);};
 for(int j=0;j<self->needs;j++)restore(self->count+j);
 for(int j=0;j<self->count;j++)restore(j);
 for(int z=steps;z;z=node(z).next)if(!action(z))restore(node(z).c-1);
 for(int z=steps;z;z=node(z).next)if(action(z)){scope[live++]=node(z).c-1;node(z).c=0;}
 emit(Load,state+1);int fine=emit(Zero);
 unwind(names,true);emit(Push);leave();patch(fine);
 unwind(names,false);emit(Push);live=names;}
// The errors that leave the lets of layer l, or its defers, as far as a `?` passes them on. What the layer declares
// may be more.
D __noinline__ int Lower::stepErrors(int l,bool late){
 Decl&v=d[l];int row=0,op=l+1,read=reads;U from=home;
 if(!v.fallible)return 0;
 enter(l);
 for(int q=v.body+1;q<v.end-1;){
 if(op<=l+v.ops&&q==d[op].name){q=d[op++].end;continue;}
 int w=word(q++);bool after=w==W("defer")||w==W("errdefer");
 if(w!=W("let")&&!after)continue;
 if(after)while(k(q)=='{')q++;else{while(q<v.end&&k(q)!='=')q++;q++;}
 if(after!=late)continue;
 Path path;while(k(q)=='a'&&k(q+1)=='.'){path.add(*this,q);q+=2;}
 int f=k(q)=='a'?path.find(*this,q++):-1,deep=0;
 // Type arguments may take more lines. `name(..)?` is the whole step, and anything else with a ? counts as all errors.
 while(q<v.end-1&&k(q)!='('&&(deep||!line(q))){deep+=k(q)=='<'?1:k(q)=='>'?-1:0;q++;}
 bool known=k(q)=='('&&f>=0&&d[f].tag==Fn&&k(t[q].mate+1)=='?';
 if(known)q=t[q].mate+1;
 else for(;q<v.end-1&&k(q)!='?'&&k(q)!='}'&&!line(q)&&k(q)!=';';q++)if(t[q].mate>q)q=t[q].mate;
 if(k(q)!='?')continue;
 for(int z=known?d[f].fails:v.fails;z;z=types.b(z))if(!listed(row,types.a(z)))row=types.make(Cons,types.a(z),row);}
 home=from;reads=read;return row;}
// Calls the constructor of layer l and leaves its result on the stack.
// Behind the call that builds layer l, whose steps may fail. Out of line: few layers do, and build() is part of lowerGive().
D __noinline__ void Lower::buildFailed(int l,int base,int x){
 emit(PushError);int err=bind(-1,U64);emit(Store,err);
 pending=base+1;if(int row=stepErrors(l,false))forward(row,err,x);}
D int Lower::build(int l,int args,int x){
 Decl&v=d[l];int n=0,base=pending;
 if(v.io&&!self->io)fail(9,x);
 // The host provides an extern service. A layer cannot.
 for(int j=0;j<v.arity;j++)if(int s=v.params[j];d[s].ops&&d[s+1].intrinsic)fail(9,x);
 for(int z=args;z&&!r->error;z=node(z).next){
 if(n>=v.count){fail(4,x);return 0;}
 if(v.muts>>n&1)fail(4,node(z).pos); // a layer cannot hold a mutable borrow
 consume(z,v.types[n++]);}
 if(n!=v.count)fail(4,x);
 if((v.needs>0)|(v.cleans!=0)|v.fallible){
 for(int j=0;j<v.needs;j++)authority(v.need[j],x);
 if(v.cleans){emit(Push);emit(Push);}
 emit(Invoke,l,n+v.needs+(v.cleans?2:0));
 if(v.fallible)buildFailed(l,base,x);
 }else emit(Invoke,l,n);
 return n;}
// Provides service s by its default layer, after the services that layer needs. For main, which
// nobody calls.
D __noinline__ void Lower::standard(int s,int level){
 for(int j=0;j<live;j++){Local&v=h->locals[scope[j]];if(v.name==-1&&v.ty==Named+s)return;}
 // The host provides a service of C functions of std. One of the program needs its own `provide`.
 if(s<base&&d[s].ops&&d[s+1].intrinsic){emit(Push);emit(Store,bind(-1,Named+s));return;}
 int l=d[s].arity?d[s].params[0]:-1;
 if(l<0||d[l].tag!=Layer||d[l].count||d[l].slot||d[l].cleans||d[l].fails||level>=MaxNeeds){fail(9,self->name);return;}
 for(int j=0;j<d[l].needs&&!r->error;j++)standard(d[l].need[j],level+1);
 build(l,0,self->name);
 if(d[l].arity>1){int q=0;while(q<d[l].arity-1&&d[l].params[q]!=s)q++;emit(Field,q);}
 emit(Store,bind(-1,Named+s));pending=0;}
// One layer for one service, without cleanups, needs no ordering. Most provides are like that.
D __noinline__ int Lower::lowerGive(int x,int entries,int body,int want,int own){
 Node&e=node(entries);int l=e.c;
 bool one=(entries!=0)&!e.next&!e.b&(l>=0);if(one){const Decl&f=d[l];one=(f.tag==Layer)&(f.arity==1)&!f.cleans;}
 if(!one)return provideAll(x,entries,body,want,own);
 int old=live,before=pending;
 build(l,e.a,x);pending=before;emit(Store,bind(-1,Named+d[l].params[0]));
 owning=own;int ty=lower(body,want);live=old;return ty;}
D __noinline__ int Lower::provideAll(int x,int entries,int body,int want,int own){
 struct Use{int layer,args,as;}use[MaxFields];
 int n=0,old=live,before=pending;
 auto add=[&](int l,int args,int as,int at){
 if(l<0||d[l].tag!=Layer)fail(9,at);
 else if(n==MaxFields)fail(8,at);
 else use[n++]={l,args,as};};
 // Nothing to build: a service without operations, or one of C functions.
 auto bare=[&](int l){
 if(l<0||d[l].tag!=Service||(d[l].ops&&!d[l+1].intrinsic))return false;
 emit(Push);emit(Store,bind(-1,Named+l));return true;};
 for(int z=entries;z&&!r->error;z=node(z).next){
 Node e=node(z);int l=e.c,as=e.b-1;
 if(e.b&&d[as].tag!=Service){fail(9,e.pos);break;}
 if(bare(l)){if(e.a||e.b)fail(9,e.pos);continue;}
 if(l>=0&&d[l].tag==Group){
 if(e.a||e.b)fail(9,e.pos);
 // Expand in source order, including nested bundles such as std.sys.Host.
 // Each pending member needs at least one leaf. Bound the full walk
 // by the number of leaves times the maximum acyclic path length.
 int pendingLayers[MaxFields],left=1;
 U budget=U(r->nf)*MaxFields;pendingLayers[0]=l;
 while(left&&!r->error){
 int id=pendingLayers[--left];
 while(d[id].tag==Group){
 Decl&group=d[id];
 if(!group.arity||!budget--){fail(9,e.pos);break;}
 if(left+group.arity>MaxFields){fail(8,e.pos);break;}
 for(int q=group.arity-1;q>0;q--)pendingLayers[left++]=group.params[q];
 id=group.params[0];}
 if(!r->error&&!bare(id))add(id,0,-1,e.pos);}
 }else add(l,e.a,as,e.pos);}
 auto lists=[](const int*v,int count,int s){for(int j=0;j<count;j++)if(v[j]==s)return true;return false;};
 auto gives=[&](Use&u,int s){return u.as>=0?u.as==s:lists(d[u.layer].params.near,d[u.layer].arity,s);};
 auto wraps=[&](Use&u,int s){return gives(u,s)&&lists(d[u.layer].need,d[u.layer].needs,s);};
 // Build in dependency order. A layer that needs a service it also provides wraps the
 // base, then wrappers stack left to right. The listed position of the base is irrelevant.
 unsigned built=0;
 for(int round=0;round<n&&!r->error;round++){
 int pick=-1;
 for(int j=0;j<n&&pick<0;j++){
 if(built>>j&1)continue;
 bool ready=true;Decl&l=d[use[j].layer];
 for(int q=0;ready&&q<l.needs;q++)for(int o=0;ready&&o<n;o++){
 if(o==j||built>>o&1||!gives(use[o],l.need[q]))continue;
 ready=wraps(use[j],l.need[q])&&wraps(use[o],l.need[q])&&o>j;}
 if(ready)pick=j;}
 if(pick<0){fail(9,x);break;}
 Use u=use[pick];Decl&l=d[u.layer];built|=1u<<pick;
 if(u.as>=0&&!lists(l.params.near,l.arity,u.as)){fail(9,x);break;}
 // One service may have only one base here.
 for(int q=0;q<l.arity;q++){
 int s=l.params[q];if(!gives(u,s)||wraps(u,s))continue;
 for(int o=0;o<n;o++)if(o!=pick&&gives(use[o],s)&&!wraps(use[o],s))fail(9,x);}
 build(u.layer,u.args,x);pending=before;
 if(l.arity==1){int made=bind(-1,Named+l.params[0]);emit(Store,made);closing(u.layer,made,x);}
 else{
 int all=bind(-1,U64);emit(Store,all);
 for(int q=0;q<l.arity;q++)if(gives(u,l.params[q])){
 emit(Load,all);emit(Field,q);emit(Store,bind(-1,Named+l.params[q]));}
 closing(u.layer,all,x);}}
 owning=own;int ty=lower(body,want);if(ty!=Bottom)unwind(old,false);
 live=old;return ty;}
