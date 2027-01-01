#pragma once
// The system programs are compiled for is always Linux. std asks for it with intrinsics.
D __noinline__ bool Lower::targetIntrinsic(int x,int ret){
 bool linux=eq(x,"target_linux");
 if(linux?ret==Bool:eq(x,"target_os")?ret==Byte:eq(x,"target_os_enum")&&nominal(ret)>=0){emit(Push,0,linux);return true;} // Os.Linux is 0
 if(eq(x,"now_ns")&&ret==U64){emit(RtOp,RtClockMonoNs);return true;}
 return false;}
constexpr U TargetOsSpace=spaceOf("std.os");
// An application guard is considered only after lowering has resolved Call.c.
// Any false conjunct proves the then arm dead. Unknown operands stay live.
D __noinline__ bool Lower::targetDead(){
 if(r->error)return false;
 auto comparison=[&](int i){
 Node&v=node(i);int op=v.op;
 if(op!=Eq&&op!=Ne&&op!='<'&&op!='>'&&op!=Le&&op!=Ge)return -1;
 Node&a=node(v.a);Node&b=node(v.b);
 if(a.op!=Call||a.a||a.c<=0||a.c>base||b.op!=Literal)return -1;
 Decl&callee=d[a.c-1];
 if(callee.space!=TargetOsSpace||callee.tag!=Fn||!callee.intrinsic||callee.ret!=Byte||
    !eq(callee.intrinsic,"target_os"))return -1;
 bool zero=eq(b.pos,"0u8");
 if(!zero&&!eq(b.pos,"1u8")&&!eq(b.pos,"2u8")&&!eq(b.pos,"3u8"))return -1;
 return int(op==Le||((op==Eq||op==Ge)&&zero)||((op==Ne||op=='<')&&!zero));};
 // Only at a foreign call, walk the already emitted operations. An open
 // Zero with a condition encloses the then arm (or while body). An open
 // Jump with a condition encloses the else arm. Patching ends that scope.
 for(int i=h->no-1;i>=0;i--){
 Op u=h->ir[i];
 // A forward edge is open until patch writes a positive destination.
 // The empty patch chain for a loop is -1. Plain branches start at 0.
 bool open=u.a==0||(u.op==Zero&&u.a==-1);
 if(!open||!u.val||(u.op!=Zero&&u.op!=Jump))continue;
 int j=int(u.val),result=1;
 while(node(j).op==And){
 int rhs=comparison(node(j).b);
 if(!rhs){result=0;break;}
 if(rhs<0)result=-1;
 j=node(j).a;}
 if(result){int lhs=comparison(j);if(lhs!=1)result=lhs;}
 if(result==(u.op==Jump))return true;}
 return false;}
// Whether a condition in the library holds on Linux: 1 or 0, or -1 when it asks something else.
// The other branch may need what only another system has, and is left out. A program's own
// branches are all checked.
D __noinline__ int Lower::targeted(int j){
 Node v=node(j);
 if(v.op==Not){int q=targeted(v.a);return q<0?q:!q;}
 if(v.op==And||v.op==Or){
 int p=targeted(v.a),q=targeted(v.b),end=v.op==Or;
 return p==end||q==end?end:p>=0&&q>=0?!end:-1;}
 Node a=node(v.op==Call?j:v.a);
 if(a.op!=Call||a.a||k(a.pos-1)!='.'||!eq(a.pos-2,"os"))return -1;
 if(v.op==Call)return eq(a.pos,"linux")?1:eq(a.pos,"windows")||eq(a.pos,"macos")?0:-1;
 // std.os.target_os() is the numeric form of std.os.target(). Keep
 // non-Linux extern calls out of the dependency graph, e.g. issetugid.
 if((v.op==Eq||v.op==Ne)&&eq(a.pos,"target_os")&&a.pos>=4&&
    k(a.pos-3)=='.'&&eq(a.pos-4,"std")&&node(v.b).op==Literal){
   int b=node(v.b).pos;
   if(eq(b,"0u8"))return v.op==Eq;
   if(eq(b,"1u8")||eq(b,"2u8")||eq(b,"3u8"))return v.op==Ne;
 }
 if(v.op==Is&&node(v.b).op==PatVariant&&eq(a.pos,"target"))return eq(node(v.b).pos,"Linux");
 return -1;}
// These library helpers allocate using Blood's native string and arena layouts.
// Use our own length-prefixed strings and region allocator instead.
// A mark of 1 says that function f is done.
D __noinline__ void runtimeBody(Lower&l,Decl&d,int f){
 auto done=[&]{l.leave();if(l.opened&&!l.r->error)l.close();l.h->mark=1;l.f[f]=*l.h;};
 // ref/blood/std/rt/str.blood:635,675,702. Our strings have no spare room: a push makes a new one.
 // So room asked for ahead is not kept, as in Blood for a string of up to 23 bytes.
 if(d.tag==Fn&&d.space==StdRuntimeSpace&&!d.needs&&!d.fails&&!d.generics&&d.count){
   bool clear=l.eq(d.name,"str_clear")&&d.muts==1&&d.count==1&&d.types[0]==Str;
   if(clear)l.emit(Load,0);
   if(clear||(l.eq(d.name,"str_with_capacity")&&d.count==2&&d.ret==Str)){
     l.emit(Push);l.emit(Push);l.emit(Push);l.emit(MemOp,MemStrFromParts);
     if(clear){l.emit(StoreInd,Str);l.emit(Push);}
     done();return;}
   if(l.eq(d.name,"str_reserve")&&d.muts==1&&d.count==3&&d.types[0]==Str){l.emit(Push);done();return;}
   // str.blood:783,831,915. With no spare room std writes to a buffer and pushes that.
   if(l.eq(d.name,"str_spare_begin")&&d.muts==1&&d.count==3&&l.nominal(d.ret)>=0&&l.d[l.nominal(d.ret)].count==2){
     l.emit(Push);l.emit(Push);l.emit(Pack,2);done();return;}
   if(l.eq(d.name,"str_spare_commit")&&d.muts==1&&d.count==4&&d.types[2]==U64){
     l.load(2);int none=l.emit(Zero);l.emit(Push,0,4);l.emit(Push);l.emit(MemOp,MemTrap);l.emit(Drop);l.patch(none);l.emit(Push);done();return;} // 4 is TRAP_BOUNDS_CHECK
   if(l.eq(d.name,"str_into_buf")&&d.muts==1&&d.count==1&&l.types.kind(d.ret)==OptionOf){
     l.emit(Push);l.emit(Pack,1);done();return;}
 }
 if(d.tag!=Fn||l.node(l.h->root).op==Contract||d.member||d.owner>=0||d.generics||d.fails||d.muts||d.moves||d.io||d.intrinsic)return;
 // ref/blood/std/rt/str.blood:605. The third argument is the allocation site.
 if(d.space==StdRuntimeSpace&&l.eq(d.name,"str_copy_bytes")&&d.count==3&&!d.needs&&
    d.types[0]==U64&&d.types[1]==U64&&d.types[2]==U64&&d.ret==Str){
   // MemStrFromParts copies all n bytes, including embedded NULs.
   l.load(0);l.load(1);l.emit(Push);l.emit(MemOp,MemStrFromParts);done();return;
 }
 // The allocation profile records what the library's own rt_alloc hands out, and that is ours. So
 // each way into it (ref/blood/std/rt/buf.blood:3780-5330) answers as with the profile off.
 if(d.space==StdRuntimeSpace&&!d.needs){
   const char*z=l.s+l.t[d.name].pos,*w="rt_prof_";int j=0;
   while(j<8&&j<l.t[d.name].len&&z[j]==w[j])j++;
   if(j==8||l.eq(d.name,"prof_mark_incomplete")||l.eq(d.name,"blood_rt_profile_exit")||l.eq(d.name,"profile_process_exit")){
     if(d.ret==Unit||d.ret==Bool||d.ret==U64){l.emit(Push);done();return;}
     if(l.eq(d.name,"rt_prof_init_env_with")){l.emit(Push);l.emit(Push);l.emit(Pack,2);done();return;}}
 }
 // Before a call that may block, a thread of the pool lets another one run. There is no pool: whatever
 // starts one asks for pthread_create, which we refuse. So these answer as outside of a pool.
 if(d.space==StdRuntimeSpace&&!d.needs){
   if(l.eq(d.name,"enter_blocking")&&l.nominal(d.ret)>=0&&l.d[l.nominal(d.ret)].count==3){
     l.emit(Push);l.emit(Push);l.emit(Push);l.emit(Pack,3);done();return;} // block_token_none()
   if((l.eq(d.name,"exit_blocking")||l.eq(d.name,"pool_block_hint"))&&d.ret==Unit||
      l.eq(d.name,"pool_host_wait_slice_ns")&&d.ret==U64){l.emit(Push);done();return;}
 }
 // ref/blood/std/rt/buf.blood:92,103, the malloc and free of the runtime. A block starts at a
 // multiple of 16, where our heap gives 8. A full heap traps here, where Blood returns 0 to a
 // caller that then traps. The guarded vault of BLOOD_RT_GUARD=1 does not exist.
 if(d.space==StdRuntimeSpace&&d.count==1&&!d.needs&&d.types[0]==U64){
   if(l.eq(d.name,"rt_alloc")&&d.ret==U64){
     l.load(0);l.emit(Push,0,8);l.emit('+',U64);l.emit(MemOp,MemAlloc);
     l.emit(Push,0,8);l.emit('+',U64);l.emit(Push,0,U(-16ll));l.emit('&',U64);done();return;}
   if(l.eq(d.name,"rt_free")&&d.ret==Unit){l.load(0);l.emit(MemOp,MemFree);done();return;}
 }
 // ref/blood/std/os.blood:460. Only priv std.env_key_ptr needs this representation.
 if(d.space!=StdSpace||!l.eq(d.name,"env_key_ptr")||d.count!=1||d.needs!=1||
    !(d.flags&Priv)||l.d[d.need[0]].space!=StdMemSpace||!l.eq(l.d[d.need[0]].name,"Arena")||
    d.types[0]!=Str||l.types.kind(d.ret)!=OptionOf)return;
 int key=l.nominal(l.types.a(d.ret));
 if(key<0||l.d[key].space!=StdSpace||!l.eq(l.d[key].name,"EnvKeyPtr")||
    l.handleWord(l.types.a(d.ret))!=0||l.d[key].types[0]!=U64)return;
 // The key is private to getenv_posix_{str,bytes}. Its owning Option
 // keeps the C string in the caller's region through the lookup.
 int at=l.bind(-1,U64);l.emit(Push);l.emit(Store,at);
 int next=l.emit(Load,at);l.load(0);l.emit(Length);l.emit('<',U64);
 int valid=l.emit(Zero);
 l.load(0);l.emit(Load,at);l.emit(RtOp,RtStrByte);int invalid=l.emit(Zero);
 l.emit(Load,at);l.emit(Push,0,1);l.emit('+',U64);l.emit(Store,at);l.emit(Jump,next);
 l.patch(valid);l.emit(Push,0,1);l.load(0);l.emit(RtOp,RtStrToCstr);
 l.emit(Pack,1);l.emit(Pack,2);int end=l.emit(Jump);
 l.patch(invalid);l.emit(Push);l.emit(Pack,1);l.patch(end);done();return;}
