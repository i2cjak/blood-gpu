#pragma once
// The system programs are compiled for is always Linux. std asks for it with intrinsics.
D __noinline__ bool Lower::targetIntrinsic(int x,int ret){
 bool linux=eq(x,"target_linux");
 if(linux?ret==Bool:eq(x,"target_os")?ret==Byte:eq(x,"target_os_enum")&&nominal(ret)>=0){emit(Push,0,linux);return true;} // Os.Linux is 0
 if(eq(x,"now_ns")&&ret==U64){emit(RtOp,RtClockMonoNs);return true;}
 return false;}
constexpr U TargetOsSpace=spaceOf("std.os");
// Whether the branch j always leaves the block around it: one of its statements does, or both arms of an if in it.
// Loops in it are not looked into: their break leaves only the loop.
D __noinline__ bool leaves(Lower&l,int j,int level=0){
 const Node&v=l.node(j);
 if(v.op==Return||v.op==Fail||v.op==Break||v.op==Continue)return true;
 if(level==8)return false;
 if(v.op==If)return v.c&&leaves(l,v.b,level+1)&&leaves(l,v.c,level+1);
 if(v.op==Block)for(int z=v.a;z;z=l.node(z).next)if(leaves(l,z,level+1))return true;
 return false;}
// Whether a condition of a program holds on Linux: 1 or 0, or -1 when that depends on more than the system.
// An application guard is considered only after lowering has resolved Call.c.
D __noinline__ int Lower::onLinux(int i,int depth){
 bool negate=false;
 while(node(i).op==Not){negate=!negate;i=node(i).a;}
 Node&v=node(i);int op=v.op;
 if(op==And||op==Or){
 if(depth==32)return -1;
 // One side is enough: false for &&, true for ||.
 int a=onLinux(v.a,depth+1),b=onLinux(v.b,depth+1),all=op==And;
 int both=a==!all||b==!all?!all:a==all&&b==all?all:-1;
 return both<0?-1:both!=negate;}
 if(op!=Is&&op!=Eq&&op!=Ne&&op!='<'&&op!='>'&&op!=Le&&op!=Ge)return -1;
 bool reverse=(op==Eq||op==Ne)&&node(v.a).op==Literal;
 Node&a=node(reverse?v.b:v.a);Node&b=node(reverse?v.a:v.b);
 if(a.op!=Call||a.a||a.c<=0||a.c>base)return -1;
 Decl&callee=d[a.c-1];
 if(callee.space!=TargetOsSpace||callee.tag!=Fn||!callee.intrinsic)return -1;
 if(op==Is||b.op==Variant){
 // The lowered pattern or variant must refer to the intrinsic's own enum.
 // Tag zero is what targetIntrinsic emits. Never infer it from spelling alone.
 if(op==Is?b.op!=PatVariant:(op!=Eq&&op!=Ne))return -1;
 if(b.a||b.next||!eq(callee.intrinsic,"target_os_enum"))return -1;
 int id=callee.ret-Named;
 if(id<0||id>=base)return -1;
 Decl&os=d[id];
 if(os.tag!=Enum||os.space!=TargetOsSpace||!eq(os.name,"Os")||
    !os.count||os.arity||!eq(os.fields[0],"Linux"))return -1;
 return int((same(os.fields[0],b.pos)!=(op==Ne))!=negate);}
 if(b.op!=Literal||callee.ret!=Byte||!eq(callee.intrinsic,"target_os"))return -1;
 bool zero=eq(b.pos,"0u8")||eq(b.pos,"0");
 if(!zero&&!eq(b.pos,"1u8")&&!eq(b.pos,"2u8")&&!eq(b.pos,"3u8")&&
    !eq(b.pos,"1")&&!eq(b.pos,"2")&&!eq(b.pos,"3"))return -1;
 return int((op==Le||((op==Eq||op==Ge)&&zero)||((op==Ne||op=='<')&&!zero))!=negate);}
// Whether the call at token x, of what only another system has, can never run.
D __noinline__ bool Lower::targetDead(int x){
 if(r->error)return false;
 // Only at a foreign call, walk the already emitted operations. An open
 // Zero with a condition encloses a then arm, while body or && RHS. An open
 // Jump with a condition encloses the else arm. Patching ends that scope.
 for(int i=h->no-1;i>=0;i--){
 Op u=h->ir[i];
 // A forward edge is open until patch writes a positive destination.
 // The empty patch chain for a loop is -1. Plain branches start at 0, or at -1 behind a constant, see lentMark().
 bool open=u.a==0||u.a==-1;
 if(!open||!u.val||(u.op!=Zero&&u.op!=Jump))continue;
 if(onLinux(int(u.val),0)==(u.op==Jump))return true;}
 // A completed if can also exclude the rest of *its own* block.
 // Parser nodes are in postorder: an earlier sibling ends before the
 // call and its enclosing block ends after it. A return inside a nested
 // condition, loop or closure cannot justify a call outside that block.
 int call=1;
 while(call<=h->nn&&(node(call).op!=Call||node(call).pos!=x))call++;
 for(int i=call+1;i<=h->nn;i++){
 if(node(i).op!=Block)continue;
 for(int z=node(i).a;z&&z<call;z=node(z).next){
 Node&guard=node(z);
 if(guard.op!=If||!guard.ty)continue;
 int active=onLinux(guard.a,0);if(active<0)continue;
 int arm=active?guard.b:guard.c;
 if(arm&&leaves(*this,arm))return true;}}
 return false;}
// Whether a pattern for std.os.Os takes Linux: 1 or 0, or -1 for a pattern of another form.
D __noinline__ int namesLinux(Lower&l,int pattern){
 bool many=l.node(pattern).op==PatOr;int found=0;
 for(int p=many?l.node(pattern).a:pattern;p;p=many?l.node(p).next:0){
 if(l.node(p).op!=PatVariant)return -1;
 found|=l.eq(l.node(p).pos,"Linux");}
 return found;}
// Whether a condition in the library holds on Linux: 1 or 0, or -1 when it asks something else.
// The other branch may need what only another system has, and is left out. A program's own
// branches are all checked. Two sorts of std also have a branch that reads items at the sizes they have in Blood. The
// other branch, which Blood's interpreter takes, gives the same result: sort_by_key is stable, and equal strings are alike.
// Nor can a slice have more than u32.MAX items: the heap is 16 GiB at most (InitStub), and an item takes 8 bytes or more.
D __noinline__ int Lower::targeted(int j){
 Node v=node(j);
 if(v.op==Not){int q=targeted(v.a);return q<0?q:!q;}
 if(v.op==And||v.op==Or){
 int p=targeted(v.a),q=targeted(v.b),end=v.op==Or;
 return p==end||q==end?end:p>=0&&q>=0?!end:-1;}
 Node a=node(v.op==Call?j:v.a);
 if(eq(self->name,"sort_unstable")&&v.op==Eq&&eq(a.pos,"STR_DATA"))return 0;
 if(eq(self->name,"sort_by_key")){
 if(v.op==Eq&&eq(a.pos,"steps"))return 0;
 if(v.op==Le&&eq(node(v.b).pos,"MAX_U64"))return 1;}
 // rt/scratch.blood: use the zero-filled buffer and volatile wipe for both
 // widths. A mapped u32 array has only half the space our words need, and
 // our buffer handle cannot be disarmed as an inline three-word header.
 if(v.op==Eq&&a.op==Call&&!a.a&&self->space==StdRuntimeSpace&&self->member&&
    (eq(self->member,"new")||eq(self->member,"wipe"))&&
    (eq(self->name,"ScratchU32")||eq(self->name,"ScratchU64"))&&
    a.pos>=4&&eq(a.pos,"steps")&&k(a.pos-1)=='.'&&eq(a.pos-2,"perf")&&
    k(a.pos-3)=='.'&&eq(a.pos-4,"std")&&node(v.b).op==Literal&&eq(node(v.b).pos,"0"))return 0;
 // rt/cstr.blood:534. A page of its own for each C string is given back by a guard in the arena, which has
 // no end here. So take the way std takes when it gets no pages: the string lies in the arena.
 if(v.op==Ne&&a.op==Var&&self->space==StdRuntimeSpace&&eq(self->name,"ffi_cstr_arena_raw")&&eq(a.pos,"cbase"))return 0;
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
 if(v.op==Is&&eq(a.pos,"target"))return namesLinux(*this,v.b);
 return -1;}
// The arm that Linux takes of a match in the library, or 0 when it does not ask for the system.
D __noinline__ int linuxArm(Lower&l,int subject,int arm){
 int x=l.node(subject).pos;
 if(l.node(subject).op!=Call||l.node(subject).a||l.k(x-1)!='.'||!l.eq(x,"target")||!l.eq(x-2,"os"))return 0;
 for(;arm;arm=l.node(arm).next){
 if(l.node(arm).c)return 0;
 int q=l.node(l.node(arm).b).op==PatWild?1:namesLinux(l,l.node(arm).b);
 if(q)return q<0?0:arm;}
 return 0;}
// The leftmost node of the tree at j. Its nodes lie one after the other and end with j. This is before
// they are lowered, see Owner::first for the same afterwards. Type arguments can lie before it.
D int treeStart(Lower&l,int j){
 for(;;){
 Node&v=l.node(j);int down=v.a;
 if(v.op==Call)down=v.b>0?v.b:v.a;
 else if(v.op==TypeName||v.op==ParamDecl||v.op==Empty||v.op==Literal||v.op==Part||v.op==Var)down=0;
 else if(v.op==Closure||(!down&&(v.op==Provide||v.op==Build||v.op==Loop||v.op==Rule||v.op==Contract)))down=v.b;
 if(down<=0)return j;
 j=down;}}
// Puts the branch at `to` in the place of the whole expression j. The node `before` ends what comes
// before the branch. The checks that come later visit every node of the function, so what is left over
// becomes empty: the other branches are never lowered.
D __noinline__ void onlyBranch(Lower&l,int j,int to,int before){
 int from=treeStart(l,j),next=l.node(j).next;
 l.node(j)=l.node(to);l.node(j).next=next;
 for(int q=from;q<j;q++)if(q<=before||q>=to)l.node(q)=Node{Empty,l.node(q).pos};}
// An if or a match in the library that asks for the system becomes the branch that Linux takes.
D __noinline__ bool Lower::settled(int j){
 if(node(j).op==If){
 int q=targeted(node(j).a);if(q<0)return false;
 Node&v=node(j);onlyBranch(*this,j,q?v.b:v.c,q?v.a:v.b);return true;}
 int arm=linuxArm(*this,node(j).a,node(j).b);if(!arm)return false;
 onlyBranch(*this,j,node(arm).a,node(arm).b);return true;}
// std/tasks.blood map and iteration helpers, width one. The item or index and the closure's
// environment are passed to the same CallSlot used by a source callback.
// Do not reset the heap at the back edge: results may own nested buffers.
#include "lower_tasks.cuh"
D __noinline__ void mapTasks(Lower&l,bool workers,bool collect){
 auto count=[&]{l.putLoad(0);if(!workers)l.put(BufOp,BufLen);};
 // The width-one par_map loop runs with a fresh dynamic cancellation scope.
 TaskRuntime rt{l};int parent=-1,child=-1;
 if(!workers){
   parent=l.hidden(U64);child=l.hidden(U64);
   rt.context();l.put(Store,parent);rt.enter(parent);l.put(Store,child);rt.install(child);}
 int out=collect?l.hidden(U64):-1,index=l.hidden(U64);
 if(collect){
 l.put(BufOp,BufNew);l.put(Store,out);
 // Reserve exactly n words before entering the callback, as Vec.with_capacity(n).
 l.putLoad(out);l.put(Push);count();l.put(BufOp,BufGrow);l.put(Drop);}
 l.put(Push);l.put(Store,index);
 int top=l.put(Load,index);count();l.put('<',U64);
 int end=l.put(Zero);
 if(collect)l.put(Load,out);
 if(!workers)l.putLoad(0);l.put(Load,index);if(!workers)l.put(BufOp,BufGet);
 l.putLoad(1);l.put(CallSlot,2,0);if(collect)l.put(BufOp,BufPush);l.put(Drop);
 l.put(Load,index);l.put(Push,0,1);l.put('+',U64);l.put(Store,index);
 l.put(Jump,top);l.patch(end);
 if(!workers){rt.install(parent);l.putLoad(child);l.put(Field,0);rt.cancel();}
 if(collect){l.put(Load,out);l.put(Pack,1);}else l.put(Push);}
// As width one in std/tasks.blood: the chunks one after the other. The callback gets the address of a
// local with its part of the list, like any mut argument.
D __noinline__ void mapChunks(Lower&l,Decl&d){
 TaskRuntime rt{l};
 l.putLoad(1);l.put(Check,1);
 int parent=l.hidden(U64),child=l.hidden(U64),from=l.hidden(U64),to=l.hidden(U64),index=l.hidden(U64),part=l.hidden(d.types[0]);
 rt.context();l.put(Store,parent);rt.enter(parent);l.put(Store,child);rt.install(child);
 rt.number(0);l.put(Store,from);rt.number(0);l.put(Store,index);
 int top=l.put(Load,from);l.putLoad(0);l.put(BufOp,BufLen);l.put('<',U64);int end=l.put(Zero);
 // The last part may be shorter, and from+chunk_len may not fit.
 l.putLoad(0);l.put(BufOp,BufLen);l.put(Store,to);
 l.putLoad(to);l.putLoad(from);l.put('-',U64);l.putLoad(1);l.put('>',U64);int last=l.put(Zero);
 l.putLoad(from);l.putLoad(1);l.put('+',U64);l.put(Store,to);l.patch(last);
 l.putLoad(0);l.putLoad(from);l.putLoad(to);l.put(BufOp,BufSlice);l.put(Store,part);
 l.putLoad(index);l.address(part);l.putLoad(2);l.put(CallSlot,3,0);l.put(Drop);
 l.putLoad(to);l.put(Store,from);l.putLoad(index);rt.number(1);l.put('+',U64);l.put(Store,index);
 l.put(Jump,top);l.patch(end);
 rt.install(parent);l.putLoad(child);l.put(Field,0);rt.cancel();l.put(Push);}
// These library helpers allocate using Blood's native string and arena layouts.
// Use our own length-prefixed strings and region allocator instead.
// A mark of 1 says that function f is done.
D __noinline__ void runtimeBody(Lower&l,Decl&d,int f){
 auto done=[&]{l.leave();if(l.opened&&!l.r->error)l.close();l.h->mark=1;if(l.r->error)l.h->no=0;l.f[f]=*l.h;};
 if(taskMap(l,d)){
   if(d.count==3){mapChunks(l,d);done();return;}
   if(d.ret==Unit&&d.types[0]==U64){parallelForTasks(l);done();return;}
   if(d.ret!=Unit&&vecElement(l,d.ret)!=l.types.b(d.types[1])){l.fail(5,d.name);return;}
   mapTasks(l,d.types[0]==U64,d.ret!=Unit);done();return;}
 if(taskNative(l,d)){TaskRuntime{l}.body(d);done();return;}
 // Shared boxes hold one backend word after the aligned count, including
 // a zero-sized payload. Keep the normal allocator, counter and free paths.
 if(d.tag==Fn&&d.space==StdSyncSpace&&!d.member&&d.count==2&&d.types[0]==U64&&
    d.types[1]==U64&&l.eq(d.name,"shared_alloc_box")){
   l.putLoad(1);l.put(Push,0,8);l.put('<',U64);int full=l.put(Zero);
   l.put(Push,0,8);l.put(Store,1);l.patch(full);}
 // Private std.tasks result buffers hold one backend word per item,
 // including narrow scalars and unit. All producers and cleanup use this stride.
 if(d.tag==Fn&&d.space==StdTasksSpace&&d.owner<0&&!d.member&&(d.flags&Priv)&&
    d.count==1&&d.types[0]==U64&&d.ret==U64&&!d.generics&&!d.muts&&!d.needs&&
    !d.fails&&l.eq(d.name,"par_slot_stride")){l.put(Push,0,8);done();return;}
 // rt/buf.blood:177. A payload of no bytes still takes a word here, see storedCell().
 if(d.tag==Fn&&d.space==StdRuntimeSpace&&d.count==2&&!d.needs&&!d.generics&&l.eq(d.name,"cell_alloc_aligned")){
   l.putLoad(0);l.putLoad(1);l.put(Eq,U64);int some=l.put(Zero);
   l.putLoad(0);l.put(Push,0,8);l.put('+',U64);l.put(Store,0);l.patch(some);}
 // ref/blood/std/rt/str.blood:635,675,702. Our strings have no spare room: a push makes a new one.
 // So room asked for ahead is not kept, as in Blood for a string of up to 23 bytes.
 if(d.tag==Fn&&d.space==StdRuntimeSpace&&!d.needs&&!d.fails&&!d.generics&&d.count){
   bool clear=l.eq(d.name,"str_clear")&&d.muts==1&&d.count==1&&d.types[0]==Str;
   if(clear)l.put(Load,0);
   if(clear||(l.eq(d.name,"str_with_capacity")&&d.count==2&&d.ret==Str)){
     l.put(Push);l.put(Push);l.put(Push);l.put(MemOp,MemStrFromParts);
     if(clear){l.put(StoreInd,Str);l.put(Push);}
     done();return;}
   if(l.eq(d.name,"str_reserve")&&d.muts==1&&d.count==3&&d.types[0]==Str){l.put(Push);done();return;}
   // str.blood:783,831,915. With no spare room std writes to a buffer and pushes that.
   if(l.eq(d.name,"str_spare_begin")&&d.muts==1&&d.count==3&&l.nominal(d.ret)>=0&&l.d[l.nominal(d.ret)].count==2){
     l.put(Push);l.put(Push);l.put(Pack,2);done();return;}
   if(l.eq(d.name,"str_spare_commit")&&d.muts==1&&d.count==4&&d.types[2]==U64){
     l.putLoad(2);int none=l.put(Zero);l.put(Push,0,4);l.put(Push);l.put(MemOp,MemTrap);l.put(Drop);l.patch(none);l.put(Push);done();return;} // 4 is TRAP_BOUNDS_CHECK
   if(l.eq(d.name,"str_into_buf")&&d.muts==1&&d.count==1&&l.types.kind(d.ret)==OptionOf){
     l.put(Push);l.put(Pack,1);done();return;}
 }
 // ref/blood/std/rt/str.blood:752. Wipes memory given by address, a byte at a time. std.hot does so with a block it
 // gives back. str_zeroize stays refused: the bytes of our strings can belong to several of them, or to a literal.
 if(d.tag==Fn&&d.space==StdRuntimeSpace&&!d.needs&&!d.fails&&!d.generics&&d.ret==Unit){
   if(l.eq(d.name,"str_zeroize")){l.fail(5,d.name);return;}
   if(l.eq(d.name,"str_volatile_zero_span")&&!d.muts&&d.count==2&&d.types[0]==U64&&d.types[1]==U64){
     l.putLoad(0);int null=l.put(Zero),top=l.put(Load,1),none=l.put(Zero);
     l.putLoad(1);l.put(Push,0,1);l.put('-',U64);l.put(Store,1);
     l.putLoad(0);l.putLoad(1);l.put(Push);l.put(MemOp,MemStoreU8);l.put(Drop);l.put(Jump,top);
     l.patch(null);l.patch(none);l.put(Push);done();return;}
 }
 if(d.tag!=Fn||l.node(l.h->root).op==Contract||d.member||d.owner>=0||d.generics||d.fails||d.muts||d.moves||d.io||d.intrinsic)return;
 // rt/arena.blood:67, for what std keeps by address in an arena: C strings and the cgroup reader. Ours has neither
 // the base nor the room that it reads, so it would always stop. A block that stays takes its place.
 if(d.space==StdRuntimeSpace&&!d.needs&&d.count==5&&d.types[0]==U64&&d.types[1]==U64&&d.types[2]==U64&&d.types[3]==Bool&&
    d.ret==U64&&l.eq(d.name,"arena_alloc")){
   int to=l.bind(-1,U64);l.put(Push);l.put(Store,to);
   l.putLoad(2);int release=l.put(Zero); // alignment 0 gives back what was taken since
   l.putLoad(2);l.put(Push,0,17);l.put('<',U64);int wide=l.put(Zero);
   cBlock(l,1,to);int end=l.put(Jump);
   l.patch(wide);l.put(Push,0,7);l.put(Push);l.put(MemOp,MemTrap);l.put(Drop); // 7 is TRAP_ARENA_OUT_OF_MEMORY
   l.patch(end);l.patch(release);l.put(Load,to);done();return;}
 // ref/blood/std/rt/str.blood:605. The third argument is the allocation site.
 if(d.space==StdRuntimeSpace&&l.eq(d.name,"str_copy_bytes")&&d.count==3&&!d.needs&&
    d.types[0]==U64&&d.types[1]==U64&&d.types[2]==U64&&d.ret==Str){
   // MemStrFromParts copies all n bytes, including embedded NULs.
   l.putLoad(0);l.putLoad(1);l.put(Push);l.put(MemOp,MemStrFromParts);done();return;
 }
 // The allocation profile records what the library's own rt_alloc hands out, and that is ours. So
 // each way into it (ref/blood/std/rt/buf.blood:3780-5330) answers as with the profile off.
 if(d.space==StdRuntimeSpace&&!d.needs){
   const char*z=l.s+l.t[d.name].pos,*w="rt_prof_";int j=0;
   while(j<8&&j<l.t[d.name].len&&z[j]==w[j])j++;
   if(j==8||l.eq(d.name,"prof_mark_incomplete")||l.eq(d.name,"blood_rt_profile_exit")||l.eq(d.name,"profile_process_exit")){
     if(d.ret==Unit||d.ret==Bool||d.ret==U64){l.put(Push);done();return;}
     if(l.eq(d.name,"rt_prof_init_env_with")){l.put(Push);l.put(Push);l.put(Pack,2);done();return;}}
 }
 // Before a call that may block, a thread of the pool lets another one run. There is no pool: whatever
 // starts one asks for pthread_create, which we refuse. So these answer as outside of a pool.
 if(d.space==StdRuntimeSpace&&!d.needs){
   if(l.eq(d.name,"enter_blocking")&&l.nominal(d.ret)>=0&&l.d[l.nominal(d.ret)].count==3){
     l.put(Push);l.put(Push);l.put(Push);l.put(Pack,3);done();return;} // block_token_none()
   if((l.eq(d.name,"exit_blocking")||l.eq(d.name,"pool_block_hint"))&&d.ret==Unit||
      l.eq(d.name,"pool_host_wait_slice_ns")&&d.ret==U64){l.put(Push);done();return;}
   // Std's own would start the pool to count its threads. It is 1 as in PoolTasks.carrier_limit, see TaskRuntime.
   if(l.eq(d.name,"pool_carrier_limit")&&!d.count&&d.ret==U64){l.put(Push,0,1);done();return;}
 }
 // ref/blood/std/rt/buf.blood:92,103, the malloc and free of the runtime. A block starts at a
 // multiple of 16, after its length, see cBlock(). A full heap traps here, where Blood returns 0 to a
 // caller that then traps. The guarded vault of BLOOD_RT_GUARD=1 does not exist.
 if(d.space==StdRuntimeSpace&&d.count==1&&!d.needs&&d.types[0]==U64){
   // sync/shared.blood:85. The payload of a box is one word here, whatever the alignment of its type.
   if(l.eq(d.name,"shared_off_for")&&d.ret==U64){l.put(Push,0,8);done();return;}
   if(l.eq(d.name,"rt_alloc")&&d.ret==U64){
     int to=l.bind(-1,U64);cBlock(l,0,to);l.put(Load,to);done();return;}
   if(l.eq(d.name,"rt_free")&&d.ret==Unit){l.putLoad(0);l.put(MemOp,MemFree);done();return;}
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
 int at=l.bind(-1,U64);l.put(Push);l.put(Store,at);
 int next=l.put(Load,at);l.putLoad(0);l.put(Length);l.put('<',U64);
 int valid=l.put(Zero);
 l.putLoad(0);l.put(Load,at);l.put(RtOp,RtStrByte);int invalid=l.put(Zero);
 l.put(Load,at);l.put(Push,0,1);l.put('+',U64);l.put(Store,at);l.put(Jump,next);
 l.patch(valid);l.put(Push,0,1);l.putLoad(0);l.put(RtOp,RtStrToCstr);
 l.put(Pack,1);l.put(Pack,2);int end=l.put(Jump);
 l.patch(invalid);l.put(Push);l.put(Pack,1);l.patch(end);done();return;}
