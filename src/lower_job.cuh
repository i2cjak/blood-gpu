#pragma once
// Only the sealed std.sys.Threads.Live operation forwards an already
// packaged job. A bare reference to thread_spawn_raw is rejected too.
D __noinline__ void Lower::checkForward(const Decl&f,int arg,int x){
 if(!rawThread(f))return;
 int owner=self->owner;
 if(!keeps()||owner<0||d[owner].tag!=Layer||d[owner].space!=StdSysSpace||
    !eq(d[owner].name,"Threads")||!d[owner].member||!eq(d[owner].member,"Live")||
    !eq(self->name,"spawn_raw")||!arg||node(arg).op!=Var||seek(node(arg).pos)!=0)fail(5,x);}

// At the public boundary inspect only the final entry literal. Its code
// must have its own frame. In particular a forwarded FnOf isn't proof.
D __noinline__ void Lower::threadTypes(Decl&f,int args,int*bound,int x){
 if(r->error)return;
 if(threadMember(f,"join")){if(f.generics!=1||bound[0]!=U64)fail(5,x);return;}
 if(!threadMember(f,"spawn"))return;
 int j=args;
 for(int i=0;i<2&&j;i++)j=node(j).next;
 int n=h->no;Op*ir=h->ir;
 if(f.generics!=2||bound[0]!=U64||bound[1]!=U64||!j||node(j).next||
    (node(j).op!=Closure&&node(j).op!=Var)||n<3||ir[n-1].op!=Pack||ir[n-1].a!=2||
    ir[n-2].op!=FramePtr||ir[n-3].op!=CodeAddr){fail(5,x);return;}
 int start=ir[n-3].a;
 if(start<0||start>=n-3||ir[start].op!=EnterClosure||!(ir[start].val&OwnFrame))fail(5,x);}

// Check just the private wrapper's emitted operations at its literal.
// The only outer loads may be the managed slot and the public entry.
// Locals created inside the closure already have pinned stack slots.
D __noinline__ void Lower::passJob(int service,const Decl&target,int arg,int x){
 if(!eq(d[service].name,"Threads")||!eq(target.name,"spawn_raw"))return;
 if(r->error)return;
 int n=h->no;Op*ir=h->ir;
 if(!keeps()||!threadMember(*self,"spawn")||self->count!=3||self->generics!=2||
    node(arg).op!=Closure||n<3||ir[n-1].op!=Pack||ir[n-1].a!=2||
    ir[n-2].op!=FramePtr||ir[n-3].op!=CodeAddr){fail(5,x);return;}
 int start=ir[n-3].a;
 if(start<0||start>=n-3||ir[start].op!=EnterClosure||ir[start].val>>32){fail(5,x);return;}
 int slot=-1,entry=-1,save=ir[start].a;
 for(int i=start+1;i<n-3;i++){
   Op u=ir[i];
   if(u.op==EnterClosure||u.op==FramePtr||u.op==LocalAddr){fail(5,x);return;}
   if((u.op!=Load&&u.op!=Store)||u.a>=save)continue;
   if(u.a<0||u.op!=Load){fail(5,x);return;}
   Local&loc=h->locals[u.a];
   if(u.a==2&&types.isFn(loc.ty))entry=u.a;
   else if(loc.ty==U64&&loc.name>=0&&eq(loc.name,"slot_addr")&&(slot<0||slot==u.a))slot=u.a;
   else{fail(5,x);return;}
 }
 if(slot<0||entry<0){fail(5,x);return;}
 ir[start].val=OwnFrame|PacketFrame|U(entry)<<32|U(slot);
 h->no=n-2; // retain CodeAddr and replace the borrowed frame
 emit('~',U64);load(slot);load(entry);emit(Field,0);emit(Pack,3);}
