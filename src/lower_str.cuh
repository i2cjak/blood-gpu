#pragma once
// Out-of-line string method and std.sys.Stdio lowering, wired to RtOp (x86_rt.cuh).
// Keeps Lower::call free of string/stdio name matching overhead.

D __noinline__ int strMethod(Lower&l,int name,int arg){
 // Receiver (str) is already on the operand stack.
 if(l.eq(name,"len")&&!arg){l.emit(Length);return U64;}
 if(l.eq(name,"is_empty")&&!arg){l.emit(Length);l.emit(Push,0,0);l.emit(Eq,U64);return Bool;}
 if(l.eq(name,"clone")&&!arg)return Str;
 if(arg&&!l.node(arg).next){
  if(l.eq(name,"starts_with")){l.lower(arg,Str);l.emit(RtOp,RtStrStartsWith);return Bool;}
  if(l.eq(name,"ends_with")){l.lower(arg,Str);l.emit(RtOp,RtStrEndsWith);return Bool;}
  if(l.eq(name,"byte")){l.lower(arg,U64);l.emit(RtOp,RtStrByte);return Byte;}
 }
 l.fail(10,name);return Bottom;
}

// The runtime call just emitted leaves its value on the stack and -errno or 0 in rdx. Pushes the
// error record or 0 behind the value, as after a call of a fallible function. path: a local with the
// path, or the number of a standard stream as in RtIoError.
D void sysFail(Lower&l,int stream,int path=-1){
 l.emit(PushError);if(path<0)l.emit(Push,0,stream);else l.emit(Load,path);
 l.emit(RtOp,RtIoError,IoErrorItem);
 l.raised=l.types.make(Cons,l.errorType(IoErrorItem));}
D __noinline__ int stdioMethod(Lower&l,int name,int arg,bool handled){
 if(!l.self->io||!arg||l.node(arg).next){l.fail(9,name);return Unit;}
 if(l.eq(name,"write_out")){
  if(!handled)l.fail(9,name);
  l.lower(arg,Str);l.emit(Write);sysFail(l,0);return Unit;
 }
 if(l.eq(name,"write_err_bytes")||l.eq(name,"write_err")){
  if(!handled)l.fail(9,name);
  l.lower(arg,Str);l.emit(RtOp,RtWriteErr);sysFail(l,1);return Unit;
 }
 if(l.eq(name,"eprintln")){
  if(handled)l.fail(9,name);
  l.lower(arg,Str);l.emit(Bytes,l.n-1,1);l.emit(Cat);l.emit(RtOp,RtWriteErr);return Unit;
 }
 l.fail(9,name);return Unit;
}
