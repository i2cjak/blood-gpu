#pragma once
// Failures. An error travels as one word: a record [declaration of its type, value, type name],
// made only when something fails. A fallible call returns it in rdx, zero on success.
//
// Every deferred action is emitted once, as a subroutine on the function's own frame, and is
// registered as a hidden local of the scope that holds it. Leaving scopes means calling the
// registered actions from the innermost outwards, so an exit costs one operation per action.
enum {Deferred=-4,        // Local.name. ty=first operation of the action, ref=the flags below
 OnError=1,MayFail=2,     // an errdefer. An action whose own error is in the local before it
 OnFine=4};               // only without an error, see Lower::closing
static_assert(Deferred>=-Before);
static_assert(Deferred!=Showing);
// Where an error goes inside the current function: to a catch clause, or out of an action.
struct Handler{int exits,base,live,error,row;Handler*outer;};
D bool Lower::listed(int row,int ty){
 for(;row;row=types.b(row))if(types.a(row)==ty)return true;
 return false;}
// Checks that the enclosing try, closure or function can receive this error type.
D void Lower::admit(int ty,int x){
 if(handler){if(ty==RowE)fail(9,x);if(!listed(handler->row,ty))handler->row=types.make(Cons,ty,handler->row);}
 else if(thunk&&thunk->inferErrors){
 if(!listed(thunk->errors,ty))thunk->errors=types.make(Cons,ty,thunk->errors);}
 else if(!listed(thunk?thunk->errors:self->fails,ty))fail(9,x);}
// Runs the actions registered above scope depth floor. The value being returned, if any, stays
// on the operand stack. On the normal path a failing action turns the exit into a failure.
D __noinline__ void Lower::unwind(int floor,bool error){
 int top=live;
 for(int j=top-1;j>=floor&&!r->error;j--){
 int id=scope[j];Local v=h->locals[id];
 if(v.name!=Deferred||(v.ref&(error?OnFine:OnError)))continue;
 emit(CallLocal,v.ty);
 if(error||!(v.ref&MayFail))continue;
 emit(Load,id-1);int fine=emit(Zero);
 live=j;raise(id-1);live=top;
 patch(fine);}}
// Leaves with the error in local err. The code after this is unreachable.
D __noinline__ void Lower::raise(int err){
 unwind(handler?handler->live:thunk?thunk->base:0,true);
 if(handler){
 for(int n=handler->base;n<pending;n++)emit(Drop);
 emit(Load,err);emit(Store,handler->error);handler->exits=emit(Jump,handler->exits);return;}
 emit(Load,err);
 if(!thunk&&self-d==r->entry){emit(Field,2);emit(Uncaught);}
 else leave(true);}
// Returns the value on the operand stack from the function or closure.
D void Lower::finish(){
 if(acting){fail(3,self->name);return;} // an action cannot return from its function
 unwind(thunk?thunk->base:0,false);leave();}
D __noinline__ int Lower::defer(Node v){
 int slot=bind(-1,U64),skip=emit(Jump),code=h->no,top=pending;
 Handler here{-1,0,live,slot,0,handler};LoopScope*outer=loop;bool nested=acting;
 emit(Push);emit(Store,slot);
 handler=&here;loop=nullptr;acting=true;pending=0;
 lower(v.a);emit(Drop);
 patchChain(here.exits);
 // unwind() looks for the error in the local just before the action. Lowering it made others since slot.
 if(here.row&&h->nl>slot+1){int last=hidden(U64);emit(Load,slot);emit(Store,last);}
 emit(RetLocal);patch(skip);
 handler=here.outer;loop=outer;acting=nested;pending=top;
 if(here.row&&(v.b||nested))fail(9,v.pos); // an errdefer cannot fail, nor what an action defers
 // The failure leaves later, from wherever this scope ends.
 for(int q=here.row;q;q=types.b(q))admit(types.a(q),v.pos);
 int id=bind(Deferred,code,(v.b?OnError:0)|(here.row?MayFail:0));h->locals[id].weight=Pinned;
 emit(Push);return Unit;}
// Registers the cleanups of layer l, whose constructor left its result in local made, as actions of this scope.
// An errdefer needs to know how the scope ends, so there is then an action for either way. The one for an
// error lies above the other: what fails on the way out runs only actions below itself.
D __noinline__ void Lower::closing(int l,int made,int x){
 Decl&v=d[l];int kinds=v.cleans,row=kinds&1?stepErrors(l,true):0;
 for(int q=row;q;q=types.b(q))admit(types.a(q),x);
 for(int error=0;error<2&&!r->error;error++){
 if(error?!(kinds&2):!(kinds&1))continue;
 int slot=bind(-1,U64),skip=emit(Jump),code=h->no,own=v.count+v.needs;
 emit(Push);emit(Store,slot);
 for(int j=0;j<own;j++)emit(Push);
 if(own+v.slot){
 emit(Load,made);if(v.arity>1)emit(Field,0);
 emit(Field,d[v.params[0]].ops);}
 else emit(Push,0,1);
 emit(Push,0,error);emit(Invoke,l,own+2);
 if(v.fallible){emit(PushError);if(error)emit(Drop);else emit(Store,slot);}
 emit(Drop);emit(RetLocal);patch(skip);
 int id=bind(Deferred,code,error?OnError:(row?MayFail:0)|(kinds&2?OnFine:0));h->locals[id].weight=Pinned;}}
// Lowers an operand of ?, ??, try or catch. errors is its row when it is a fallible call,
// whose error is then in local err. Otherwise the operand is an ordinary value.
D __noinline__ int Lower::attempt(int j,int want,int own,int&errors,int&err){
 bool brief=node(j).op==Variant&&!node(j).c&&node(j).b==1; // .f(..), a call when the expected type declares f
 bool direct=node(j).op==Call||node(j).op==CallOf||brief;
 accept=direct;expected=want;raised=0;owning=own;
 int ty=lower(j,brief?want:0);
 errors=direct?raised:0;raised=0;accept=false;err=-1;
 if(errors){err=bind(-1,U64);emit(Store,err);}
 return ty;}
// Turns the error of a fallible call into a failure here. The value stays on success.
D void Lower::forward(int errors,int err,int x){
 for(int q=errors;q;q=types.b(q))admit(types.a(q),x);
 emit(Load,err);int fine=emit(Zero);raise(err);patch(fine);}
D __noinline__ int Lower::propagate(Node v,int want,int own){
 if(!v.a){ // `_ => ?` passes the caught error on
 if(caught<0){fail(3,v.pos);return Bottom;}
 for(int q=caughtRow;q;q=types.b(q))admit(types.a(q),v.pos);
 raise(caught);return Bottom;}
 int errors,err,ty=attempt(v.a,want,own,errors,err),x=v.pos;
 if(errors){forward(errors,err,x);return ty;}
 int kind=types.kind(ty),ret=thunk?thunk->ret:self->ret;
 if(kind!=OptionOf&&kind!=ResultOf){fail(9,x);return Bottom;}
 int id=bind(-1,ty);emit(Store,id);pending--;
 emit(Load,id);emit(Field,0);
 if(kind==OptionOf){
 int none=emit(Zero);emit(Load,id);emit(Field,1);int end=emit(Jump);patch(none);
 if(types.kind(ret)!=OptionOf)fail(9,x);
 emit(Push);emit(Pack,1);pending++;finish();patch(end);return types.a(ty);}
 int ok=emit(Zero);
 if(types.kind(ret)==ResultOf&&!handler){
 if(types.b(ret)!=types.b(ty))fail(4,x);
 emit(Load,id);pending++;finish();}
 else{emit(Load,id);emit(Field,1);wrap(types.b(ty),x);}
 patch(ok);emit(Load,id);emit(Field,1);return types.a(ty);}
// Pushes the full name of a type, as an uncaught error reports it.
D __noinline__ void Lower::label(int decl){
 auto first=[&](int q){while(k(q-1)=='.'&&k(q-2)=='a')q-=2;return q;};
 auto text=[&](int q){int a=t[first(q)].pos;emit(Bytes,a,t[q].pos+t[q].len-a);};
 int space=d[decl].where;
 if(space){text(space);emit(Bytes,t[d[MalformedItem].name-1].pos,1);emit(Cat);} // the dot of std.Malformed
 text(d[decl].name);if(space)emit(Cat);}
// In a catch, Fault and ns.Fault can name a struct even when it has
// fields. A variant must include its enum name. Normalize in cover()
// so catches() binds it as a record.
D __noinline__ int Lower::named(int j){
 Node&q=node(j);
 if(q.op!=PatStruct&&q.op!=PatVariant)return -1;
 bool dotted=q.op==PatVariant&&q.b>=0;
 if(q.op==PatVariant&&!dotted&&k(q.pos-1)=='.')return -1;
 int last=dotted?q.b:q.pos,x=last;while(k(x-1)=='.'&&k(x-2)=='a')x-=2;
 Path path;for(;x<last;x+=2)path.add(*this,x);
 int decl=path.find(*this,last);
 if(dotted){
 if(decl>=0&&d[decl].tag==Enum)return decl;
 path.add(*this,last);decl=path.find(*this,q.pos);}
 if(decl<0||d[decl].tag!=Struct)return -1;
 if(q.op==PatVariant){
 if(q.a&&!(q.c&2))return -1;
 q.op=PatStruct;q.c&=1;}
 return decl;}
// Raises the error value on the operand stack.
D __noinline__ void Lower::wrap(int ty,int x){
 int decl=nominal(ty),value=bind(-1,ty);emit(Store,value);
 if(decl<0){fail(9,x);return;}
 admit(ty,x);
 emit(Push,0,decl);emit(Load,value);label(decl);emit(Pack,3);
 int err=bind(-1,U64);emit(Store,err);raise(err);}
D __noinline__ int Lower::failure(Node v){
 int ty=0,base=pending;
 if(node(v.a).op==Variant&&!node(v.a).c){
 // `.Name` belongs to the only error type of the signature that has it. A closure whose errors are not written passes
 // them on to the function around it.
 Thunk*at=thunk;while(at&&at->inferErrors)at=at->outer;
 for(int q=at?at->errors:self->fails;q;q=types.b(q)){
 int decl=nominal(types.a(q));if(decl<0||d[decl].tag!=Enum)continue;
 for(int j=0;j<d[decl].count;j++)if(same(d[decl].fields[j],node(v.a).pos)){if(ty)fail(4,v.pos);ty=types.a(q);}}
 if(!ty){fail(9,v.pos);return Bottom;}}
 ty=consume(v.a,ty,2);pending=base;
 if(types.kind(ty)==Failing){ // a caught error of several types
 int err=bind(-1,U64);emit(Store,err);
 for(int q=types.b(ty);q;q=types.b(q))admit(types.a(q),v.pos);
 raise(err);return Bottom;}
 wrap(ty,v.pos);return Bottom;}
D __noinline__ int Lower::fallback(Node v,int want,int own){
 int errors,err,base=pending,ty=attempt(v.a,want,own,errors,err);
 if(errors){
 if(listed(errors,RowE))fail(9,v.pos);
 emit(Load,err);int fine=emit(Zero);emit(Drop);pending=base;
 owning=own;lower(v.b,ty);patch(fine);return ty;}
 int kind=types.kind(ty);if(kind!=OptionOf&&kind!=ResultOf){fail(9,v.pos);return Bottom;}
 bool kept=false;int id=bind(-1,ty);emit(Store,id);pending=base;
 emit(Load,id);emit(Field,0);int zero=emit(Zero),end;ty=types.a(ty);
 // Some is variant 1, Ok is variant 0.
 if(kind==ResultOf){owning=own;lower(v.b,ty);kept=lent==h->no;end=emit(Jump);patch(zero);emit(Load,id);emit(Field,1);if(v.ty==ChosenArm)cloneArm(ty,v.pos);}
 else{emit(Load,id);emit(Field,1);if(v.ty==ChosenArm)cloneArm(ty,v.pos);end=emit(Jump);patch(zero);owning=own;lower(v.b,ty);kept=lent==h->no;}
 patch(end);lend(kept);return ty;}
D __noinline__ int Lower::attemptBlock(Node v,int want,int own){
 int old=live,base=pending,x=v.pos,slot=bind(-1,U64),errors,err;
 bool some=!v.c&&types.kind(want)==OptionOf; // such a try drops the error, whichever it is
 Handler here{-1,base,live,slot,0,handler};handler=&here;
 int inner=v.c?want:some||types.kind(want)==ResultOf?types.a(want):0,ty;
 if(node(v.a).op==Call||node(v.a).op==CallOf){
 ty=attempt(v.a,inner,own,errors,err);
 if(errors)forward(errors,err,x);}
 else{owning=own;ty=lower(v.a,inner);}
 handler=here.outer;live=old+1;
 if(!v.c){
 int value=bind(-1,U64);emit(Store,value);
 if(some){
 emit(Push,0,1);emit(Load,value);emit(Pack,2);int end=emit(Jump);
 if(!here.row)fail(9,x); // nothing in it fails
 patchChain(here.exits);emit(Push);emit(Pack,1);patch(end);
 live=old;return types.make(OptionOf,ty==Bottom&&inner?inner:ty);}
 emit(Push);emit(Load,value);emit(Pack,2);int end=emit(Jump);
 if(!here.row||types.b(here.row)){fail(9,x);return Bottom;} // exactly one error type
 patchChain(here.exits);emit(Push,0,1);emit(Load,slot);emit(Field,1);emit(Pack,2);patch(end);
 live=old;return types.make(ResultOf,ty==Bottom&&inner?inner:ty,types.a(here.row));}
 // In the library the calls that can fail may all lie in a branch for another system, see targeted().
 if(!here.row&&keeps()){pending=base;live=old;return ty;}
 int end=emit(Jump,-1);patchChain(here.exits);pending=base;
 cover(v.b,here.row,x);
 ty=catches(v.b,slot,here.row,ty,want,own,end);
 patchChain(end);live=old;return ty;}
// Checks which errors the arms of a catch clause cover. An error type is covered once a struct
// pattern or all variants of an enum have matched it. A `_` or a binding gets the errors that are
// left when it is reached as its ty. Catches nest in their arms, so the tables for this must not lie
// in the frame of catches().
D __noinline__ void Lower::cover(int arms,int row,int x){
 // Each variant has a bit in seen, those of one error type stand together from its from[] on. open[]: how many are not covered.
 int error[MaxFields],n=0,bits=0;unsigned short open[MaxFields],from[MaxFields];U seen[MaxFields]={};
 for(int q=row;q;q=types.b(q)){if(n==MaxFields){fail(8,x);return;}
 int decl=nominal(error[n]=types.a(q));from[n]=bits;bits+=open[n]=decl>=0&&d[decl].tag==Enum?d[decl].count:1;n++;}
 if(bits>64*MaxFields){fail(8,x);return;}
 auto left=[&]{int m=0;for(int j=0;j<n;j++)m+=open[j]!=0;return m;};
 for(int arm=arms;arm;arm=node(arm).next){
 Node&a=node(arm);bool many=node(a.b).op==PatOr;
 if(!left()){fail(4,a.pos);return;}
 for(int p=many?node(a.b).a:a.b;p;p=many?node(p).next:0){
 Node&q=node(p);
 if(q.op==PatBind&&q.c){fail(4,q.pos);return;} // a const is no error
 if(q.op==PatWild||q.op==PatBind){
 int rest=0;for(int j=n-1;j>=0;j--)if(open[j])rest=types.make(Cons,error[j],rest);
 q.ty=rest;
 if(!a.c)for(int j=0;j<n;j++)open[j]=0;
 continue;}
 // The arm must name the error type. A bare or leading-dot variant is not enough.
 int decl=named(p),at=-1;
 for(int j=0;decl>=0&&j<n;j++)if(nominal(error[j])==decl)at=j;
 if(at<0||!open[at]){fail(4,q.pos);return;}
 bool whole=!a.c;
 for(int z=q.a;z;z=node(z).next){int sub=node(z).op==PatField?node(z).a:z;whole&=!sub||irrefutable(sub);}
 if(!whole)continue;
 int slot=d[decl].tag==Struct?0:field(error[at],q.pos,Enum);if(slot<0)return;
 slot+=from[at];
 if(!(seen[slot>>6]>>(slot&63)&1)){seen[slot>>6]|=1ull<<(slot&63);open[at]--;}}}
 if(left())fail(9,x);}
// The arms of a catch clause, after cover().
D __noinline__ int Lower::catches(int arms,int slot,int row,int ty,int want,int own,int&end){
 int outerCaught=caught,outerRow=caughtRow,result=ty;
 for(int arm=arms;arm&&!r->error;arm=node(arm).next){
 Node a=node(arm);int miss=-1,names=live;bool many=node(a.b).op==PatOr;
 int outer=reuse,first=live,matched=-1,passed=0; // passed: what `_ => ?` passes on
 for(int p=many?node(a.b).a:a.b;p&&!r->error;p=many?node(p).next:0){
 Node&q=node(p);bool last=!many||!q.next;int skip=-1,&out=last?miss:skip;
 if(q.op==PatWild||q.op==PatBind){
 passed=q.ty;
 if(q.op==PatBind){
 bool one=passed&&!types.b(passed);
 emit(Load,slot);
 if(one)emit(Field,1);
 q.b=name(q.pos,one?types.a(passed):types.make(Failing,Unit,passed));}
 }else{
 int decl=named(p),error=0;
 for(int z=row;z;z=types.b(z))if(nominal(types.a(z))==decl)error=types.a(z);
 if(types.b(row)){emit(Load,slot);emit(Field,0);emit(Push,0,nominal(error));emit(Eq,U64);out=emit(Zero,out);}
 int value=bind(-1,error);emit(Load,slot);emit(Field,1);emit(Store,value);
 pattern(p,value,error,out);}
 if(!last){matched=emit(Jump,matched);patchChain(skip);if(reuse<0)reuse=first;}}
 patchChain(matched);reuse=outer;
 if(a.c){lower(a.c,Bool);pending--;miss=emit(Zero,miss);}
 caught=slot;caughtRow=passed;owning=own;
 int branch=lower(a.a,result==Bottom?want:result);pending--;
 caught=outerCaught;caughtRow=outerRow;live=names;
 if(result==Bottom)result=branch;
 end=emit(Jump,end);patchChain(miss);}
 return result;}
