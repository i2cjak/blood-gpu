#pragma once
// Out-of-line lowering for built-in std.sys.{Stdio, Env, Fs, Clock} calls (Call with b == -1).
// svc (stored in Node.c): 0 = Stdio, 1 = Env, 2 = Fs / std.sys.write_text, 3 = Clock.
// Decl.io bitmask: 1 = Stdio, 2 = Env, 4 = Fs, 8 = Clock (15 = Host).

D __noinline__ int sysWrapOptionStr(Lower&l,int x){
 int opt=l.types.make(OptionOf,Str);
 if(!opt){l.fail(8,x);return Bottom;}
 int id=l.bind(-1,Str);l.emit(Store,id);
 l.emit(Load,id);
 int none=l.emit(Zero);
 l.emit(Push,0,1);l.emit(Load,id);l.emit(Pack,2);
 int end=l.emit(Jump);
 l.patch(none);
 l.emit(Push,0,0);l.emit(Pack,1);
 l.patch(end);
 return opt;
}

D __noinline__ int sysMethod(Lower&l,int svc,int x,int a,bool handled){
 if(svc==0){ // std.sys.Stdio
  if(!(l.self->io&1)){l.fail(9,x);return Bottom;}
  return stdioMethod(l,x,a,handled);
 }
 if(svc==1){ // std.sys.Env
  if(!(l.self->io&2)){l.fail(9,x);return Bottom;}
  if(!a||l.node(a).next){l.fail(4,x);return Bottom;}
  if(l.eq(x,"var")){l.lower(a,Str);l.emit(RtOp,RtEnvVar);return sysWrapOptionStr(l,x);}
  if(l.eq(x,"arg")){l.lower(a,U64);l.emit(RtOp,RtEnvArg);return sysWrapOptionStr(l,x);}
  l.fail(10,x);return Bottom;
 }
 if(svc==2){ // std.sys.Fs (and std.sys.write_text)
  if(!(l.self->io&4)){l.fail(9,x);return Bottom;}
  if(l.eq(x,"exists")){
   if(!handled||!a||l.node(a).next){l.fail(9,x);return Bottom;}
   l.lower(a,Str);l.emit(RtOp,RtFsExists);
   l.emit(Push,0,0);l.raised=l.types.make(Cons,l.errorType(IoErrorItem));return Bool;}
  if(l.eq(x,"read_text")){
   if(!handled||!a||l.node(a).next){l.fail(9,x);return Bottom;}
   int old=l.live;l.lower(a,Str);int path=l.bind(-1,Str);l.emit(Store,path);l.emit(Load,path);l.emit(RtOp,RtFsReadText);
   sysFail(l,0,path);l.live=old;
   l.emit(RtOp,RtUtf8,MalformedItem);
   l.raised=l.types.make(Cons,l.errorType(MalformedItem),l.raised);return Str;}
  if(l.eq(x,"write_text")||l.eq(x,"write")){
   if(!handled||!a||!l.node(a).next||l.node(l.node(a).next).next){l.fail(9,x);return Bottom;}
   int old=l.live;l.lower(a,Str);int path=l.bind(-1,Str);l.emit(Store,path);l.emit(Load,path);
   l.lower(l.node(a).next,Str);l.emit(RtOp,RtFsWrite);sysFail(l,0,path);l.live=old;return Unit;}
  l.fail(10,x);return Bottom;
 }
 if(svc==3){ // std.sys.Clock
  if(!(l.self->io&8)||a){l.fail(9,x);return Bottom;}
  if(l.eq(x,"monotonic_ns")){l.emit(RtOp,RtClockMonoNs);return U64;}
  l.fail(10,x);return Bottom;
 }
 l.fail(9,x);return Bottom;
}
