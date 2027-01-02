#pragma once
D __noinline__ int Lower::scopeToken(Node&call,int ty){
 for(int j=live-1;j>=floor;j--){
 int id=scope[j];Local&v=h->locals[id];
 if(v.name==-1&&v.ref<0&&v.ty==ty){
 if(thunk&&j<thunk->base)break;
 // Give ownership the actual place. The qualified path is no longer a call.
 call.op=Var;call.a=call.c=0;call.b=id+1;
 h->owns=1;emit(Load,id);return ty;}}
 fail(9,call.pos);return Bottom;}

// taskScope saves three consecutive pinned locals. A provider introduced
// inside the body cannot redirect forks away from the frame it created.
D __noinline__ int Lower::scopedFork(Node&v,int want){
 for(int j=live-1;!thunk&&j>=floor;j--){
 int id=scope[j];Local&local=h->locals[id];
 if(local.name!=-1||local.ref>=0)continue;
 if(id<2)break;
 v.c=id+1;
 return taskFork(v,want,id-1,id,id-2);}
 fail(21,v.pos);return Bottom;}

constexpr U StdTimeSpace=spaceOf("std.time");
// Native Deterministic runs the body before its timer can run. An expired
// duration raises Timeout before entering the child or evaluating any body code.
D __noinline__ int Lower::taskTimeout(Node&v,int want,int own){
 int timeout=-1;
 for(int level=0;level<names.levels()&&timeout<0;level++)
 for(unsigned p=Names::spelled("Timeout",7,StdTasksSpace);;p++){
   int i=names.at(level,p);if(i<0)break;
   Decl&e=d[i];
   if(i<base&&e.tag==Struct&&!e.member&&!e.count&&e.space==StdTasksSpace&&eq(e.name,"Timeout")){timeout=i;break;}}
 if(timeout<0){fail(9,v.pos);return Bottom;}
 int before=pending,ty=lower(v.a),id=nominal(ty);pending=before;
 if(ty!=Bottom){
   if(id<0||id>=base||d[id].space!=StdTimeSpace||!eq(d[id].name,"Duration")||
      d[id].tag!=Struct||d[id].count!=1||d[id].types[0]!=I64){fail(4,v.pos);return Bottom;}
   emit(Field,0);emit(Push);emit(Le,I64);int positive=emit(Zero);
   int saved=live;emit(Pack,0);wrap(Named+timeout,v.pos);live=saved;patch(positive);}
 if(r->error)return Bottom;
 LoopScope*outside=loop;loop=nullptr;
 Node child{TaskScope,v.pos,0,v.b,0,0,0};
 h->owns=1; // Owner::captures looks at what the body reads
 int outer=h->nl;
 int result=taskScope(child,want,own);
 // The inline arm is isolated. Its locals may change, but it cannot
 // return from the caller or mutate a captured binding.
 for(int j=v.b-1;j>v.a&&!r->error;j--){
   Node&q=node(j);
   if(q.op==Return|| (q.op==Assign&&q.c>0&&q.c<=outer)){fail(9,q.pos);break;}
   if(q.op==Var&&q.b>0&&q.b<=outer){
     Local&captured=h->locals[q.b-1];
     if(captured.ref==ByAddress){fail(9,q.pos);break;}}
   if(q.op==Set||q.op==Mut){
     int z=q.a;
     while(z>0&&(node(z).op==Member||node(z).op==Index))z=node(z).a;
     if(z>0&&node(z).op==Var&&node(z).b>0&&node(z).b<=outer){fail(9,q.pos);break;}}
   if(q.op==Closure)while(j>v.a+1&&node(j-1).pos>=q.pos)j--;}
 loop=outside;return ty==Bottom?Bottom:result;}

D __noinline__ int Lower::taskScope(Node&v,int want,int own){
 int start=live,service=-1,parent=-1;
 // The job installed its inherited context. Only scopes entered by this
 // worker can supply a lexical parent in this frame.
 int boundary=thunk?max(floor,thunk->base):floor;
 for(int j=live-1;j>=boundary;j--){
 int id=scope[j];Local&local=h->locals[id];
 if(local.name==-1&&local.ref<0){parent=id;break;}}
 // Use the same dispatch table as a source call, including a provider
 // passed through needs or held by the enclosing layer.
 for(int level=0;level<names.levels()&&service<0;level++)
 for(unsigned p=Names::spelled("Tasks",5,StdTasksSpace);;p++){
 int i=names.at(level,p);if(i<0)break;
 if(i<base&&d[i].tag==Service&&d[i].space==StdTasksSpace&&eq(d[i].name,"Tasks")){service=i;break;}}
 if(service<0||guard||(thunk&&!thunk->isWorker)||!provider(service)){fail(20,v.pos);return Bottom;}
 // Keep this provider for cleanup and forks even if an inner provide shadows it.
 int providerId=hidden(Named+service);emit(Store,providerId);
 int enter=-1,exitOp=-1,token=-1,context=-1;
 for(int i=service+1;i<=service+d[service].ops;i++){
 int x=d[i].name;
 if(eq(x,"scope_enter"))enter=i;
 else if(eq(x,"scope_exit"))exitOp=i;
 else if(eq(x,"token"))token=i;
 else if(eq(x,"scope_context"))context=i;}
 if(enter<0||exitOp<0||token<0||context<0||d[enter].count!=2||d[exitOp].count!=1||
    d[token].count!=1||d[context].count!=1){fail(20,v.pos);return Bottom;}
 auto callOp=[&](int sig){emit(Load,providerId);emit(CallSlot,d[sig].count+1,d[sig].slot);};
 auto save=[&](int ty,int ref=0){
 int id=bind(-1,ty,ref);h->locals[id].weight=Pinned;emit(Store,id);return id;};
 auto swapToken=[&](int id){
 emit(Push,0,1);emit(Load,id);emit(Pack,2);callOp(context);};
 h->locals[providerId].weight=Pinned;
 if(parent>=0)emit(Load,parent);
 else{emit(Push);emit(Pack,1);callOp(context);}
 if(v.a){
 emit(Push,0,1);
 int ty=lowerData(v.a,U64);
 if((ty!=U64&&ty!=U32)||s[t[v.a].pos]==39){fail(4,v.a);return Bottom;}
 emit(Pack,2);}
 else{emit(Push);emit(Pack,1);}
 callOp(enter);
 int frame=save(d[enter].ret);
 emit(Load,frame);callOp(token);
 // Negative Local.ref identifies the block where this hidden token dies.
 // The timeout wrapper can supply a temporary node with the same body.
 int current=save(d[token].ret,-v.b);
 swapToken(current);
 int old=save(d[context].ret);
 if(r->error)return Bottom;
 // Use the same cleanup path as defer, below every user defer in the body.
 int skip=emit(Jump),action=h->no;
 swapToken(old);emit(Drop);emit(Load,frame);callOp(exitOp);emit(Drop);
 emit(RetLocal);patch(skip);
 int cleanup=bind(Deferred,action);h->locals[cleanup].weight=Pinned;
 owning=own;
 Node&body=node(v.b);
 int ty;
 if(body.op==TaskGroup){
 owning=0;ty=taskGroup(body,want,frame,current,providerId);body.ty=ty;}
 else ty=lower(v.b,want);
 if(ty!=Bottom)unwind(start,false);
 live=start;return ty;}
