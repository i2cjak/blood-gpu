#pragma once
// Function values and literal closures leave the inferred row in raised.
// A forwarded parameter still carries E, to be bound by its own caller.
D __noinline__ int callbackErrors(Lower&l,int j,int row,bool untold){
 Node&v=l.node(j);
 int errors=l.raised;
 if(v.op==Var&&v.b)errors=l.types.b(l.h->locals[v.b-1].ty);
 else if(v.op!=Var&&v.op!=Closure){l.fail(5,v.pos);return row;}
 // untold: the type of this closure has no `fails E`. Owner::callbacks checks what the callee does with it.
 if(untold&&errors){if(v.c>=0)v.c=~v.c;l.callsBack=true;}
 for(int q=errors;q;q=l.types.b(q)){
 int ty=l.types.a(q);
 if(!l.listed(row,ty)){
 row=l.types.make(Cons,ty,row);
 if(!row){l.fail(8,v.pos);return 0;}}}
 return row;}
// A direct @inline block fails into the caller's enclosing handler. The
// callee has already returned, leaving its value and the error on the stack.
D __noinline__ void passInline(Lower&l,int errors,int x){
 int old=l.live,err=l.bind(-1,U64);l.emit(Store,err);
 l.pending++;l.forward(errors,err,x);l.live=old;}
