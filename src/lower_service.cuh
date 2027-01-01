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
 emit(Load,reach(self->inputs()-1));emit(Field,d[self->home].ops);emit(Field,l.needs+j);return l.types[j];}
 return 0;}
// The body of a layer's constructor. Its arguments are the parameters, then the needed providers.
D void Lower::construct(){
 int layer=self-d,held=self->needs+self->count+self->slot,env=-1,lets=self->slot?node(h->root).a:0;
 // Upstream gives a let no access to parameters, services or other lets, and takes no block.
 int names=live;
 for(int z=lets;z&&!r->error;z=node(z).next){
 if(node(node(z).a).op==Block)fail(5,node(z).pos);
 live=0;lower(z);emit(Drop);pending=0;}
 live=names;
 if(held){
 for(int j=0;j<self->needs;j++)emit(Load,self->count+j);
 for(int j=0;j<self->count;j++)emit(Load,j);
 for(int z=lets;z&&!r->error;z=node(z).next)emit(Load,node(z).c-1);
 emit(Pack,held);env=bind(-1,U64);emit(Store,env);}
 int made=0;
 for(int j=0;j<self->arity&&!r->error;j++){
 int s=self->params[j];
 for(int q=1;q<=d[s].ops;q++){
 int code=::operation(*this,layer,d[s+q].name);
 if(code>=0)made++;else if(d[s+q].standard())code=s+q;else{fail(9,self->name);return;}
 emit(Address,code);}
 if(held)emit(Load,env);
 emit(Pack,d[s].ops+(held>0));}
 if(made!=self->ops)fail(9,self->name);
 if(self->arity>1)emit(Pack,self->arity);}
// Calls the constructor of layer l and leaves its result on the stack.
D int Lower::build(int l,int args,int x){
 Decl&v=d[l];int n=0;
 if(v.io&&!self->io)fail(9,x);
 // The host provides an extern service. A layer cannot.
 for(int j=0;j<v.arity;j++)if(int s=v.params[j];d[s].ops&&d[s+1].intrinsic)fail(9,x);
 for(int z=args;z&&!r->error;z=node(z).next){
 if(n>=v.count){fail(4,x);return 0;}
 if(v.muts>>n&1)fail(4,node(z).pos); // a layer cannot hold a mutable borrow
 consume(z,v.types[n++]);}
 if(n!=v.count)fail(4,x);
 for(int j=0;j<v.needs;j++)authority(v.need[j],x);
 emit(Invoke,l,n+v.needs);return n;}
// Provides service s by its default layer, after the services that layer needs. For main, which
// nobody calls.
D __noinline__ void Lower::standard(int s,int level){
 for(int j=0;j<live;j++){Local&v=h->locals[scope[j]];if(v.name==-1&&v.ty==Named+s)return;}
 int l=d[s].arity?d[s].params[0]:-1;
 if(l<0||d[l].tag!=Layer||d[l].count||d[l].slot||level>=MaxNeeds){fail(9,self->name);return;}
 for(int j=0;j<d[l].needs&&!r->error;j++)standard(d[l].need[j],level+1);
 build(l,0,self->name);
 if(d[l].arity>1){int q=0;while(q<d[l].arity-1&&d[l].params[q]!=s)q++;emit(Field,q);}
 emit(Store,bind(-1,Named+s));pending=0;}
// One layer for one service needs no ordering. Most provides are like that.
D __noinline__ int Lower::provide(int x,int entries,int body,int want,int own){
 Node&e=node(entries);int l=e.c;
 bool one=(entries!=0)&!e.next&!e.b&(l>=0);if(one){const Decl&f=d[l];one=(f.tag==Layer)&(f.arity==1);}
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
 if(l.arity==1)emit(Store,bind(-1,Named+l.params[0]));
 else{
 int all=bind(-1,U64);emit(Store,all);
 for(int q=0;q<l.arity;q++)if(gives(u,l.params[q])){
 emit(Load,all);emit(Field,q);emit(Store,bind(-1,Named+l.params[q]));}}}
 owning=own;int ty=lower(body,want);live=old;return ty;}
