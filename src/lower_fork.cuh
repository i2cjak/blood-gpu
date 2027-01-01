#pragma once
// Only a synchronous Tasks provider may receive this job. Its closure
// borrows the issuing frame until the provider returns the raw Task.
D __noinline__ int Lower::taskFork(Node&v,int want,int frame,int token,int providerId,RaceArm*arm){
 int x=v.pos,service=h->locals[providerId].ty-Named;
 if(unsigned(service)>=unsigned(base)||d[service].tag!=Service||d[service].space!=StdTasksSpace||
    !eq(d[service].name,"Tasks")||guard){fail(21,x);return Bottom;}
 int sig=-1;
 for(int i=service+1;i<=service+d[service].ops;i++)if(eq(d[i].name,"fork")){sig=i;break;}
 if(sig<0||d[sig].count!=2||d[sig].types[0]!=h->locals[frame].ty){fail(21,x);return Bottom;}
 // The operation returns Task<(), NoError>. Use its resolved declaration
 // even when the application defines types with the same names.
 int raw=d[sig].ret,task=nominal(raw),args=applied(raw);
 if(task<0||task>=base||d[task].space!=StdTasksSpace||!eq(d[task].name,"Task")||
    d[task].generics!=2||!args||!types.b(args)){fail(21,x);return Bottom;}
 int errorTy=types.a(types.b(args)),hint=0;
 if(arm)hint=want;
 else if(want&&nominal(want)==task&&applied(want))hint=types.a(applied(want));
 h->owns=1;
 // Only ticket[0] is needed at width one. Until publication this cell
 // holds [pending, parent token]. It stays in the caller's region.
 int cell=hidden(U64);
 if(r->error)return Bottom;
 h->locals[cell].weight=Pinned;
 emit(Push);emit(Load,token);emit(Pack,2);emit(Store,cell);
 int skip=emit(Jump),entry=h->no,old=live,stack=pending;
 v.a=h->nl+1; // first local of the worker, one-based like Var.b
 Thunk worker{0,live,Unit,true,false,thunk};worker.isWorker=true;
 LoopScope*outer=loop;bool wasActing=acting;
 int parentCatch=caught,parentRow=caughtRow;
 thunk=&worker;loop=nullptr;acting=true;pending=0;caught=-1;caughtRow=0;
 worker.save=hidden(U64);
 emit(EnterClosure,worker.save);
 int previous=hidden(U64),inherited=hidden(U64),value=hidden(U64);
 TaskRuntime rt{*this};
 rt.context();emit(Store,previous);
 emit(Load,cell);emit(Field,1);emit(Store,inherited);rt.install(inherited);
 // Failures land here after the body's deferred actions, never in an
 // enclosing try. The internal error record carries its value at field 1.
 Handler trap{-1,0,live,value,0,handler};handler=&trap;
 int ty=consume(v.b,hint,2);
 handler=trap.outer;
 if(ty!=Bottom){
   emit(Store,value);emit(Push);emit(Load,value);emit(Pack,2);}
 if(trap.row){
   if(!arm&&types.b(trap.row))fail(9,x);
   errorTy=types.a(trap.row);
   int done=emit(Jump);patchChain(trap.exits);
   emit(Push,0,1);emit(Load,value);
   // A race must be able to raise the original typed error after all joins.
   if(!arm)emit(Field,1);
   emit(Pack,2);patch(done);}
 emit(Store,value);rt.install(previous);
 // Store the outcome before announcing it. TaskRuntime::take moves
 // state 1 to state 2 when the handle is consumed.
 emit(Load,cell);emit(Load,value);emit(SetField,1);
 emit(Load,cell);emit(Push,0,1);emit(SetField,0);
 emit(Push);leave();
 live=old;pending=stack;thunk=worker.outer;loop=outer;acting=wasActing;
 caught=parentCatch;caughtRow=parentRow;
 if(r->error)return Bottom;
 if(!arm&&ty==Bottom)ty=hint?hint:Unit;
 if(loose(ty)||types.isClosure(ty)){fail(4,x);return Bottom;}
 patch(skip);
 emit(Load,frame);emit(CodeAddr,entry);emit(FramePtr);emit(Pack,2);
 emit(Load,providerId);emit(CallSlot,3,d[sig].slot);
 if(arm){*arm={cell,trap.row};return ty;}
 // Seal the raw cancellation address and task ID with our own cell.
 // outcome=None distinguishes the typed handle from an inline raw one.
 int inner=hidden(U64);
 emit(Field,0);emit(Store,inner);
 emit(Load,inner);emit(Field,0);emit(Load,inner);emit(Field,1);
 emit(Load,cell);emit(Push);emit(Pack,1);emit(Pack,4);emit(Pack,1);
 int parameters[2]={ty,errorTy};
 return instance(task,parameters,x);}

// Width one publishes before fork returns. Keep the first error until
// a success replaces it. Cancellation does not skip later dispatches.
D __noinline__ int Lower::raceOk(Node&v,int want,int frame,int token,int providerId){
 int service=h->locals[providerId].ty-Named,join=-1,cancel=-1;
 for(int i=service+1;i<=service+d[service].ops;i++){
 if(eq(d[i].name,"join_raw"))join=i;
 if(eq(d[i].name,"cancel"))cancel=i;}
 if(join<0||cancel<0||!v.a){fail(21,v.pos);return Bottom;}
 int result=hidden(U64),won=hidden(Bool),ty=Bottom,row=0;
 bool fallible=true;
 put(Push);put(Store,won);
 for(int j=v.a;j&&!r->error;j=node(j).next){
 Node&a=node(j);RaceArm arm{};
 int t=taskFork(a,ty==Bottom?want:ty,frame,token,providerId,&arm);
 if(r->error)return Bottom;
 a.ty=t;
 if(t!=Bottom)ty=t;
 if(!arm.row)fallible=false;
 for(int q=arm.row;q&&!r->error;q=types.b(q)){
 int e=types.a(q);if(!listed(row,e))row=types.make(Cons,e,row);}
 // Temporarily keep the raw handle's local number on its arm.
 a.c=hidden(U64);put(Store,a.c);
 TaskRuntime{*this}.ready(arm.cell);
 int skip=-1;
 if(j!=v.a){
 putLoad(won);int open=put(Zero);skip=put(Jump);patch(open);}
 putLoad(arm.cell);put(Field,1);put(Field,0);
 int ok=put(Zero);
 if(j==v.a){putLoad(arm.cell);put(Field,1);put(Field,1);put(Store,result);}
 int done=put(Jump);patch(ok);
 putLoad(arm.cell);put(Field,1);put(Field,1);put(Store,result);
 put(Push,0,1);put(Store,won);
 putLoad(token);putLoad(providerId);put(CallSlot,2,d[cancel].slot);put(Drop);
 patch(done);if(skip>=0)patch(skip);}
 if(r->error)return Bottom;
 for(int j=v.a;j;j=node(j).next){
 Node&a=node(j);
 putLoad(a.c);putLoad(providerId);put(CallSlot,2,d[join].slot);put(Drop);
 a.c=-(token+1);}
 v.c=row;
 if(fallible){
 v.b=row;
 for(int q=row;q&&!r->error;q=types.b(q))admit(types.a(q),v.pos);
 putLoad(won);int failed=put(Zero),done=put(Jump);
 patch(failed);raise(result);patch(done);}
 putLoad(result);return ty;}
