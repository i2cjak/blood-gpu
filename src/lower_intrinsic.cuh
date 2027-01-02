#pragma once
#include "lower_buf.cuh"
#include "lower_size.cuh"
#include "byte_ops.cuh"
#include "lower_simd.cuh"
#include "mem_ops.cuh"
#include "x86_atomic.cuh"
// A tagged address retains a real reference edge to the only legal entry.
// Publication replaces it with a call returning a single word.
constexpr U StdWorkerSpace=spaceOf("std.rt.worker");
constexpr U ThreadStart=1,ThreadJoin=2;
template<class L> D __noinline__ void bindWorker(L&l,int x,bool start){
 // Count names before inspecting signatures. A duplicate may have
 // failed its own signature pass and have no result type yet.
 int found=-1;
 for(int i=0;i<l.r->nf;i++){
   const Decl&f=l.d[i];
   if(f.space!=l.home||f.tag!=Fn||f.owner>=0||f.member||!l.eq(f.name,"compute"))continue;
   if(found>=0){l.fail(22,x);return;}
   found=i;
 }
 if(found<0){l.fail(22,x);return;}
 const Decl&f=l.d[found];
 if(f.intrinsic||f.generics||f.inputs()||f.io||f.fallible||f.ret!=U64){l.fail(22,x);return;}
 l.emit(Address,found,start?ThreadStart:ThreadJoin);
}
// How fork_u8_slice_ptr d may answer in the operation of std that asks for it: 1 with a packed copy, where the bytes
// are finished and only read, or 2 with our words, or 0 for no. See packedInput for the other raw pointers.
D __noinline__ int bytesThrough(Lower&l,Decl&d){
 int name=l.self->name;
 if(d.space!=StdSpace||!l.eq(d.name,"fork_u8_slice_ptr"))return 0;
 // sys/process/linux_chdir.blood:570 makes the strings for chdir and execve before the call, also after an error.
 // Line 402 reads the four bytes of an errno into a [u8; 4] and puts them together. Read into our words, they are
 // the errno in the first one, and the others stay 0.
 return l.eq(name,"linux_fork_exec_prepared")?1:l.eq(name,"fork_read_child_errno")?2:0;}
// Before each block of the C heap of std stand two words: a mark made from its address, and its length.
// realloc needs the length, and stops at a block without the mark, which came from elsewhere.
constexpr U BlockMark=0x6b636f6c42204331ull;
constexpr int BlockHead=16,BlockSize=-1,BlockTo=-2,BlockSteps=11;
__device__ const Op blockSteps[]={
 // A new block, aligned to 16. The two pieces lie one after the other.
 {Load,BlockSize},{MemOp,MemAlloc},{Push,0,BlockHead+8},{MemOp,MemAlloc},{Drop},
 {Push,0,BlockHead+15},{'+',U64},{Push,0,U(-16ll)},{'&',U64},{Store,BlockTo},{Load,BlockTo},
 // Its head.
 {Push,0,16},{'-',U64},{Push},{Load,BlockTo},{Push,0,BlockMark},{'^',U64},{MemOp,MemStoreU64},{Drop},
 {Load,BlockTo},{Push,0,8},{'-',U64},{Push},{Load,BlockSize},{MemOp,MemStoreU64},{Drop}};
// Makes a block of the bytes in local `size` and puts it into local `to`, or only writes the head of
// the block that is in `to`.
D __noinline__ void cBlock(Lower&l,int size,int to,bool head=false){
 for(int j=head?BlockSteps-1:0;j<int(sizeof blockSteps/sizeof*blockSteps);j++){
 const Op&o=blockSteps[j];l.emit(o.op,o.a==BlockSize?size:o.a==BlockTo?to:o.a,o.val);}}
// Turns a slice of bytes into the address of a packed copy. The word before the copy, which was its
// length, is the slice, so that packedBack() can return what C writes there.
D __noinline__ void packedOut(Lower&l){
 int old=l.live,from=l.bind(-1,U64),to=l.bind(-1,U64);
 l.put(Store,from);l.put(Load,from);l.put(Load,from);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Store,to);
 l.put(Load,to);l.put(Push);l.put(Load,from);l.put(MemOp,MemStoreU64);l.put(Drop);
 l.put(Load,to);l.put(Push,0,8);l.put('+',U64);l.live=old;}
// Takes such an address, unless it is null, from the stack.
D __noinline__ void packedBack(Lower&l){
 int old=l.live,p=l.bind(-1,U64);
 l.put(Store,p);l.put(Load,p);int none=l.put(Zero);
 l.put(Load,p);l.put(Push,0,8);l.put('-',U64);l.put(LoadInd);l.put(Load,p);l.put(RtOp,RtBytesBack);l.put(Drop);
 l.patch(none);l.live=old;}
// The audited destination calls copy a complete byte span to a word slice.
// Leave its descriptor on the stack for the enclosing memcpy/memmove.
// Other raw pointers must never see a descriptor as a byte address.
template<class L> D __noinline__ bool sliceDestination(L&l,Decl&d,bool inner){
 int site=l.callSite,name=l.self->name;
 if(site<2)return false;
 int at=inner?site-2:site;
 if(!l.same(site,d.name)||l.k(at+1)!='('||l.k(at+3)!='('||l.k(at+5)!=')'||l.k(at+6)!=',')return false;
 if(d.space==StdRuntimeSpace&&l.self->space==StdRuntimeSpace&&l.eq(at+2,"rt_slice_ptr")){
   if(l.eq(name,"raw_read_into"))return l.eq(at,"rt_memmove")&&l.eq(at+4,"buf");
   if(l.eq(name,"cgroup_read_all_with_cap"))return l.eq(at,"rt_memcpy")&&l.eq(at+4,"out");
 }
 return d.space==StdSpace&&l.self->space==StdSpace&&
    (l.eq(name,"winp_append_pinned_bytes")||l.eq(name,"winp_append_pinned"))&&
    l.eq(at,"winp_rt_memcpy")&&l.eq(at+2,"winp_slice_u8_ptr")&&l.eq(at+4,"tmp");
}

template<class L> D __noinline__ void copyToWords(L&l){
 // [slice, dst offset, source, src offset, count]. Check the whole-slice
 // assumption before using the same unpacker as mutable extern arguments.
 int old=l.live,count=l.bind(-1,U64),ptr=l.bind(-1,U64);
 l.put(Store,count);l.put('+',U64);l.put(Store,ptr);
 l.put(Push);l.put(Eq,U64);l.put(Check);
 l.put(Dup);l.put(BufOp,BufLen);l.put(Load,count);l.put(Eq,U64);l.put(Check);
 l.put(Load,ptr);l.put(RtOp,RtBytesBack);l.live=old;
}

constexpr U StdOsSpace=spaceOf("std.os");
// A packed copy is valid only for a completed input whose consumer reads
// within the frame. In particular ktls_recv and terminal reads need writes, see rawBytes().
// rt/term_exit/api.blood:107 copies registration bytes. The three step /
// property calls use te_cleanup_step_for: off is copied at 453/458, on at
// 469/480 and 532/537. The write at 499 finishes synchronously (206).
// win_exit.blood:423 copies undo data before publication, 359 copies the
// request before the worker starts. tests/raw_sources.py pins these bodies.
template<class L> D __noinline__ bool packedInput(L&l,Decl&d){
 int name=l.self->name;
 if(d.space==StdRuntimeSpace&&l.eq(d.name,"rt_slice_ptr")){
   // The two host calls only test for null. The Windows worker gets its
   // own request buffer (twx_fill_wreq_buf), populated before spawning.
   if(l.self->space==StdOsSpace)return l.eq(name,"term_win_exit_write_bounded")||
     l.eq(name,"term_write_once")||l.eq(name,"term_read_once")||
     l.eq(name,"term_exit_step_for")||l.eq(name,"term_exit_set_prop_for");
   if(l.self->space!=StdRuntimeSpace)return false;
   // twx_set_undo_publish copies the bytes into the inactive snapshot.
   return l.eq(name,"term_win_exit_set_undo")||l.eq(name,"slice_eq_u8")||l.eq(name,"ffi_cstr_arena_bytes")||
     l.eq(name,"rt_win_wtf8_token_str")||l.eq(name,"term_exit_write_owned_once")||
     l.eq(name,"term_exit_write_bounded")||l.eq(name,"term_exit_step")||l.eq(name,"term_exit_register")||
     (l.eq(name,"cgroup_read_all_with_cap")&&l.eq(l.callSite+2,"cpath"));
 }
 if(d.space==StdOsSpace&&l.eq(d.name,"net_slice_ptr"))
   return (l.self->space==StdSpace&&l.eq(name,"send_vectored2_flags"))||
          (l.self->space==StdOsSpace&&l.eq(name,"ktls_send_record"));
 return d.space==StdSpace&&l.self->space==StdSpace&&l.eq(d.name,"winp_slice_u8_ptr")&&l.eq(name,"win_pipe_write_all");
}

// The other pointers to bytes, each with the functions of std that use it. tests/raw_sources.py pins them.
template<class L> D __noinline__ bool rawBytes(L&l,Decl&d){
 int name=l.self->name;
 // Filled by C during the call and copied back right after it, see external().
 if((d.space==StdOsSpace&&l.self->space==StdOsSpace&&l.eq(d.name,"net_slice_ptr")&&l.eq(name,"ktls_recv"))||
    (d.space==StdRuntimeSpace&&l.self->space==StdRuntimeSpace&&l.eq(d.name,"rt_slice_ptr")&&l.eq(name,"term_exit_read_owned_once"))){
   packedOut(l);return true;}
 // The kernel reads the bytes of a send after this function has returned, up to its completion. Until then
 // std leaves the buffer as it is. So the copy is never released.
 if(d.space==StdSysSpace&&l.eq(d.name,"uring_slice_ptr")&&l.eq(name,"UringSendTable")&&l.self->member&&l.eq(l.self->member,"insert")){
   int old=l.live,p=l.bind(-1,U64);
   l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Push,0,8);l.put('+',U64);l.put(Store,p);
   l.put(Load,p);l.put(MemOp,MemKeep);l.put(Drop);l.put(Load,p);l.live=old;return true;}
 // Only Windows and macOS get here: these functions, or all that call them, test for the system first.
 if(d.space!=StdSpace)return false;
 if(l.eq(d.name,"physical_path_slice_ptr")&&l.eq(name,"darwin_fd_path")){
   l.put(Drop);l.put(Push);l.put(Push);l.put(MemOp,MemTrap);return true;}
 return false;}
// The addresses std takes for a call into Windows: win_ov_addr, win_fs_u16_ptr and so on. Whatever calls them has tested for
// the system, or is about to call into Windows, which is refused here. tests/windows_addresses.py checks that. So
// this code never runs, and would trap. winp_slice_u8_ptr is not among them: it also feeds rt_memcpy, see bytesThrough().
D __noinline__ bool windowsOnly(Lower&l,Decl&d,int x){
 const char*z=l.s+l.t[d.name].pos;
 if(l.t[d.name].len<5||z[0]!='w'||z[1]!='i'||z[2]!='n'||!l.keeps()||!(d.flags&Priv)||d.generics||d.needs||d.fallible||
    (d.space!=StdSpace&&d.space!=StdSysSpace&&d.space!=StdRuntimeSpace)||l.eq(d.name,"winp_slice_u8_ptr"))return false;
 if(!(d.ret==U64&&d.count==1&&(l.eq(x,"atomic_addr")||l.eq(x,"rt_slice_ptr")))&&
    !(l.types.isSlice(d.ret)&&d.count==3&&l.eq(x,"rt_slice_from_parts")))return false;
 for(int j=0;j<d.count;j++)l.put(Drop);
 l.put(Push);l.put(Push);l.put(MemOp,MemTrap);return true;}

// Cells of std.sync that hold one backend word with the value, or the address of its record. All their
// readers and writers go through these intrinsics, and each has eight bytes of its own:
// - ChanWait, ChanAddrs, ChanQueue, ChanCell and Mutex are at least that large in Blood too.
// - A ring slot (sync/channel.blood, Channel.new) keeps its item at offset 8 or later and its stride is a
//   multiple of 16, so the word fits for every T, also one without a size.
// - The box of a Shared<Atomic<T>> has room for a word, see runtimeBody. It holds the address of the Atomic's record.
// IoSlot allocates size_of<T> for the item of its waiter, which can be less. So its operations stay refused,
// and with them every waiter node that the functions below could meet.
enum {NoCell,MovedCell,CopiedCell};
D bool syncType(Lower&l,int ty,const char*name){
 int decl=l.nominal(ty);return decl>=0&&l.d[decl].space==StdSyncSpace&&l.eq(l.d[decl].name,name);}
D __noinline__ int syncCell(Lower&l,int ty,int owner,int member){
 if(param(ty))return !member&&(l.eq(owner,"ring_try_send_fast")||l.eq(owner,"ring_try_send_contended")||
   l.eq(owner,"ring_try_recv_fast")||l.eq(owner,"ring_try_recv_contended")||l.eq(owner,"ring_demote_some_locked")||
   l.eq(owner,"chan_try_send_locked")||l.eq(owner,"chan_wait_register")||l.eq(owner,"chan_wait_take"))?MovedCell:NoCell;
 if(syncType(l,ty,"Mutex"))return l.eq(owner,"shared_take_mutex_slow")||(member&&l.eq(owner,"Shared"))?MovedCell:NoCell;
 if(syncType(l,ty,"Atomic"))return !member&&(l.eq(owner,"shared_atomic_box")||l.eq(owner,"shared_atomic_take"))?MovedCell:NoCell;
 if(l.eq(owner,"IoSlot"))return NoCell;
 if(syncType(l,ty,"ChanWait")||syncType(l,ty,"ChanAddrs"))return CopiedCell;
 if(syncType(l,ty,"ChanQueue"))return MovedCell;
 return syncType(l,ty,"ChanCell")&&(!member||l.eq(owner,"Channel"))?MovedCell:NoCell;}
// SharedWrap is a record of one field, and the cell is that field. A record starts one word before it.
D bool wrappedCell(Lower&l,int ty){
 if(!syncType(l,ty,"SharedWrap")||l.types.kind(ty)!=Instance)return false;
 int inner=l.types.a(l.types.b(ty));
 return syncType(l,inner,"ChanCell")||syncType(l,inner,"Mutex")||syncType(l,inner,"SharedAtomicView");}
// Cells outside std.sync that hold one moved word. std.hot puts the payload of a box behind a header of 32
// bytes, and only its own functions read either. uring_leak_bytes never reads what it stores.
D __noinline__ int storedCell(Lower&l,int ty){
 // Only all_n publishes these results. Read them back for a successful
 // Vec or drop precisely the slots selected by par_drop_done_bits.
 Decl&fn=*l.self;
 if(ty==Param&&fn.space==StdTasksSpace&&!fn.member&&fn.owner<0&&fn.count&&fn.types[0]==U64){
   if(fn.generics==2&&fn.count==3&&fn.types[1]==U64&&l.types.isFn(fn.types[2])&&
      l.types.kind(l.types.b(fn.types[2]))==ResultOf&&l.eq(fn.name,"all_n"))return MovedCell;
   if(fn.generics==1&&(fn.flags&Priv)){
     if(fn.count==1&&fn.ret==Unit&&l.eq(fn.name,"par_drop_slot"))return MovedCell;
     if(fn.count==3&&fn.types[1]==U64&&fn.types[2]==U64&&
        l.eq(fn.name,"par_slot_buf_into_vec")&&vecElement(l,fn.ret)==Param)return MovedCell;}}
 if(l.home==StdHotSpace&&param(ty))return MovedCell;
 int decl=l.nominal(ty);if(decl<0)return NoCell;
 if((l.home==StdHotSpace||l.eq(l.self->name,"hot_cell_hdr_ok"))&&l.d[decl].space==StdRuntimeSpace&&l.eq(l.d[decl].name,"HotCellHeader"))return CopiedCell;
 return l.home==StdSysSpace&&l.eq(l.self->name,"uring_leak_bytes")?MovedCell:NoCell;}
// tasks.blood:2954. A SlicePin is a record of one slice, and these read it back from the address of the pin.
D __noinline__ bool pinnedSlice(Lower&l,int ty){
 return l.types.isSlice(ty)&&!l.self->member&&(l.self->space==StdTasksSpace||l.self->space==StdRuntimeSpace)&&
   (l.eq(l.self->name,"slice_elem_mut_at")||l.eq(l.self->name,"slice_elem_swap_at"));}
// Arguments are already on the operand stack. Unsupported names must produce
// diagnostics: intrinsic declarations have no callable body.
template<class L> D __noinline__ void expandIntrinsic(L&l,Decl&d,const int*bound,int x,int bufferKind){
 if(lowerBuf(l,d,x,bufferKind,bound))return;
 if(lowerBytes(l,d,x,bufferKind))return;
 if(lowerSimd(l,d,x))return;
 if(windowsOnly(l,d,x))return;
 int n=d.count,*p=d.types.near,a=n?p[0]:0,b=n>1?p[1]:0,r=d.ret;
 auto&t=l.types;
 // Mutex.with and try_with (sync/mutex.blood) take va from mutex_parts_addrs.
 // The two Shared methods get it from mutex_addrs_id. Both are the address of
 // MutexSlot.value, a dedicated backend word even for u8. Do not extend this to
 // arbitrary std.sync addresses, see syncCell.
 int owner=l.self->name,m=l.self->member;
 bool slot=l.keeps()&&l.home==StdSyncSpace&&d.space==StdRuntimeSpace&&m&&bound&&bound[0]==Param&&
   ((l.eq(owner,"Mutex")&&(l.eq(m,"with")||l.eq(m,"try_with")))||
    (l.eq(owner,"Shared")&&(l.eq(m,"with_mutex")||l.eq(m,"try_with_mutex"))));
 // Shared<T> stores a moved word at ptr + off. shared_alloc_box reserves
 // the whole slot. Do not apply this to packed arrays or raw addresses.
 if(l.keeps()&&l.home==StdSyncSpace&&a==U64&&!d.needs&&!d.fallible&&!d.muts){
   if(d.space==StdRuntimeSpace&&bound&&bound[0]==Param&&m&&l.eq(owner,"Shared")&&
      (l.eq(m,"new")||l.eq(m,"try_unwrap")||l.eq(m,"release")||l.eq(m,"release_with")))slot=true;
   // SharedSliceHdr already contains the borrowed data address and length. The address is that of a
   // stored word, or of the words of a Vec (shared_slice_ptr).
   if(d.space==StdRuntimeSpace&&n==1&&r==Param&&bound&&t.isSlice(bound[0])&&l.eq(x,"cell_load_at")&&
      (l.eq(owner,"shared_borrow_slice")||l.eq(owner,"shared_borrow_raw")))return;
   // The private view is a one-field record around the stored word.
   if(d.space==StdSyncSpace&&n==1&&l.eq(d.name,"shared_view_at")&&l.eq(x,"cell_load_at")&&
      m&&l.eq(owner,"Shared")&&l.eq(m,"with")){
     l.put(LoadInd);l.put(Pack,1);return;}
   int cell=!bound?0:d.space==StdRuntimeSpace?syncCell(l,bound[0],owner,m):0;
   if(cell&&n==1&&l.eq(x,"cell_load_at")){
     l.put(LoadInd);if(cell==CopiedCell)l.separate(bound[0],x);return;}
   if(cell==CopiedCell)l.separate(bound[0],x); // the caller may go on changing its own
   if(cell)slot=true;
   if(d.space==StdSyncSpace&&n==1&&bound&&l.eq(d.name,"shared_view_at")&&l.eq(x,"cell_load_at")&&wrappedCell(l,bound[0])){
     l.put(Push,0,8);l.put('-',U64);return;}
 }
 // Only the u64 instantiations admitted by threadTypes use these generic slots.
 if(l.keeps()&&d.space==StdRuntimeSpace&&bound&&
    ((l.threadMember(*l.self,"spawn")&&(bound[0]==Param||bound[0]==Param+1))||
     (l.threadMember(*l.self,"join")&&bound[0]==Param))&&
    (l.eq(x,"cell_load_at")||l.eq(x,"cell_store_at"))){
   if(n==1&&a==U64&&l.eq(x,"cell_load_at")){l.put(LoadInd);return;}
   if(n==2&&a==U64&&l.eq(x,"cell_store_at")){l.put(StoreInd);l.put(Push);return;}
 }
 if(l.keeps()&&bound&&a==U64&&d.space==StdRuntimeSpace&&l.s[l.t[x].pos]=='c'&&!d.needs&&!d.fallible&&!d.muts){
   bool load=n==1&&l.eq(x,"cell_load_at");
   if(load&&pinnedSlice(l,bound[0])){l.put(LoadInd);return;}
   // The all_n winner publishes its error before the release store to
   // err_state. Only par_option_take reads and clears it after quiescence.
   // The address below denotes the sole field, a backend Option word.
   if(l.self->space==StdTasksSpace&&!m&&l.self->owner<0&&t.kind(bound[0])==OptionOf){
     int inner=t.a(bound[0]);
     bool store=n==2&&b==Param&&r==Unit&&l.eq(x,"cell_store_at");
     if(inner==Param&&l.self->generics==1&&l.self->count==1&&l.self->types[0]==U64&&
        l.self->ret==bound[0]&&(l.self->flags&Priv)&&l.eq(owner,"par_option_take")){
       if(load&&r==Param){l.put(LoadInd);return;}
       slot|=store;}
     if(store&&inner==Param+1&&l.self->generics==2&&l.self->count==3&&
        t.kind(l.self->ret)==ResultOf&&t.b(l.self->ret)==inner&&l.eq(owner,"all_n"))slot=true;}
   int cell=load||l.eq(x,"cell_store_at")?storedCell(l,bound[0]):0;
   if(cell&&load){l.put(LoadInd);if(cell==CopiedCell)l.separate(bound[0],x);return;}
   if(cell)slot=true;}
 // std.cell keeps the address of a Cell to itself, so it also owns a whole word.
 if((slot||(l.home==StdCellSpace&&l.keeps()))&&!d.needs&&!d.fallible&&!d.muts){
   if(!slot&&l.eq(x,"atomic_addr")&&n==1&&r==U64){l.put(FieldAddr,0);return;}
   if(l.eq(x,"cell_store_at")&&n==2&&a==U64&&r==Unit){
     // Only a mut parameter may take memory out of a call, says region.cuh. This is another way.
     int old=l.live,word=l.bind(-1,U64);
     l.put(Store,word);l.put(Load,word);l.put(StoreInd);
     l.put(Load,word);l.put(MemOp,MemKeep);l.live=old;return;}
   if(l.eq(x,"cell_load_at")&&n==1&&a==U64){
     // A lock takes the value out and moves it back in a defer. There is no
     // other reader until then. Cell.get instead returns an independent copy.
     l.put(LoadInd);if(!slot||l.whole(Param))l.separate(bound?t.subst(r,bound):r,x);return;}
 }
 if(l.eq(x,"str_push")&&n==2&&a==Str&&b==Str&&r==Unit&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   int old=l.live,rx=l.bind(-1,Str),ra=l.bind(-1,U64);
   l.put(Store,rx);l.put(Store,ra);
   l.put(Load,ra);l.put(Load,ra);l.put(LoadInd);
   l.put(Load,rx);l.put(Cat);l.put(StoreInd,Str);l.put(Push);
   l.live=old;return;
 }
 if(l.eq(x,"volatile_zero_slice")&&n==1&&t.isSlice(a)&&r==Unit&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   int elem=bound?t.subst(t.a(a),bound):t.a(a);
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   for(int j=0;j<d.bounds;j++)l.put(Drop);
   atomicOr(&l.self->flags,int(Wipes));l.put(ByteOp,ByteZero,0);return;
 }
 // Hardware SHA-512 / SHA-1 block compression: validate state length and return false so callers
 // take their pure-Blood fallback untouched (same contract as upstream BIR VM / no-HW targets).
 if((l.eq(x,"try_crypto_sha512_blocks")||l.eq(x,"try_crypto_sha1_blocks"))&&n==2&&
    t.isSlice(a)&&t.a(a)==(l.eq(x,"try_crypto_sha512_blocks")?U64:U32)&&
    t.isSlice(b)&&t.a(b)==Byte&&r==Bool&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   l.put(Drop);l.put(LoadInd);l.put(Push,0,l.eq(x,"try_crypto_sha512_blocks")?7:4);
   l.put(ViewAddr);l.put(Drop);l.put(Push,0,0);return;
 }
 if(l.eq(x,"crypto_sha256_blocks")&&n==2&&t.isSlice(a)&&t.a(a)==U32&&
    t.isSlice(b)&&t.a(b)==Byte&&r==Unit&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   l.put(MemOp,MemSha256Blocks);return;
 }
 if(l.eq(x,"try_crypto_ghash_blocks")&&n==3&&t.isSlice(a)&&t.a(a)==Byte&&
    t.isSlice(b)&&t.a(b)==Byte&&t.isSlice(p[2])&&t.a(p[2])==Byte&&
    r==Bool&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   l.put(Drop);l.put(Push,0,15);l.put(ViewAddr);l.put(Drop);
   l.put(LoadInd);l.put(Push,0,15);l.put(ViewAddr);l.put(Drop);l.put(Push,0,0);return;
 }
 if(l.eq(x,"try_crypto_aes_ctr_xor")&&n==4&&t.isSlice(a)&&t.a(a)==Byte&&
    t.isSlice(b)&&t.a(b)==Byte&&t.isSlice(p[2])&&t.a(p[2])==Byte&&t.isSlice(p[3])&&t.a(p[3])==Byte&&
    r==Bool&&d.muts==1&&!d.needs&&!d.fallible&&!d.moves){
   l.put(MemOp,MemAesCtrCheck);return;
 }
 if(l.eq(x,"crc32_ieee_update")&&n==2&&a==U32&&t.isSlice(b)&&t.a(b)==Byte&&
    r==U32&&!d.muts&&!d.needs&&!d.fallible&&!d.moves){
   l.put(MemOp,MemCrc32Ieee);return;
 }
 // Only plain values: in a generic body the size of T is not known, and a pointer stored at a raw
 // address would not keep its record alive.
 if(l.eq(x,"cell_store_at")&&n==2&&a==U64&&r==Unit&&!d.needs&&!d.fallible&&!d.muts){
   int elem=bound?t.subst(b,bound):b;
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   int wb=elem==Bool?1:widthOf(elem);
   l.put(Push,0,0);l.put(AtomicOp,AtomicStore,atomicMeta(wb,false,true));return;
 }
 // std.slice.new: len copies of a plain value. The caller's arena is our heap, so its provider,
 // which lies above the arguments, is not needed.
 if(l.eq(x,"region_slice_new")&&n==2&&a==U64&&t.isSlice(r)&&t.a(r)==b&&d.needs==1&&!d.fallible&&!d.muts&&!d.moves){
   int elem=bound?t.subst(b,bound):b;
   if((elem!=Bool&&!number(elem))||l.d[d.need[0]].space!=StdMemSpace||!l.eq(l.d[d.need[0]].name,"Arena")){l.fail(5,x);return;}
   l.put(Drop);l.put(BufOp,BufFilled);return;
 }
 // rt/io.blood:36 borrows raw bytes for one write to a descriptor and never writes through the
 // slice, so a copy in words says the same. ReadMap exposes read-only data. The spare room of a string is always empty here, see
 // runtimeBody. Other uses of rt_slice_from_parts may write.
 if(l.eq(x,"rt_slice_from_parts")&&l.keeps()&&n==3&&b==U64&&p[2]==U64&&
    ((d.space==StdRuntimeSpace&&(l.eq(d.name,"diag_slice")||l.eq(d.name,"str_spare_pin_slice")))||
     (d.space==StdSpace&&l.eq(d.name,"mmtbl_pub_slice")&&l.self->file==d.file&&l.self->member&&
      l.eq(l.self->name,"ReadMap")&&l.eq(l.self->member,"view_of")))&&
    t.isSlice(r)&&t.a(r)==Byte&&!d.needs&&!d.fallible&&!d.muts&&!d.moves){
   int old=l.live,len=l.bind(-1,U64),at=l.bind(-1,U64);
   l.put(Store,len);l.put(Store,at);l.put(Drop);
   l.put(Load,at);l.put(Load,len);l.put(Push);l.put(MemOp,MemStrFromParts);l.put(RtOp,RtStrWords);
   l.live=old;return;
 }
 // The words of a mut [u64] are the array itself, so what the kernel writes there is seen.
 if(d.muts==1&&n==1&&r==U64&&t.isSlice(a)&&(t.a(a)==U64||t.a(a)==I64)&&!d.needs&&!d.fallible&&!d.moves&&l.eq(x,"rt_slice_ptr")){
   l.put(LoadInd);l.put(MemOp,MemBufDataPtr);return;}
 // std passes the address of a record that holds a slice, and reads the slice back from there. A slice is
 // one word here.
 if(l.eq(x,"rt_slice_mut_at")&&l.keeps()&&n==1&&a==U64&&t.isSlice(r)&&!d.needs&&!d.fallible&&!d.muts&&!d.moves){
   l.put(LoadInd);return;}
 bool unwrap=l.eq(x,"atomic_into_inner"); // the one that takes over its argument
 if(d.needs||d.fallible||d.muts||(unwrap?d.moves>1:d.moves)){l.fail(4,x);return;}
 if(!n){
   if(l.keeps()&&l.home==StdWorkerSpace&&d.space==l.home&&r==U64&&!d.generics&&
      (l.eq(x,"worker_start")||l.eq(x,"worker_join"))){
     bindWorker(l,x,l.eq(x,"worker_start"));return;}
   if(l.eq(x,"steps")&&r==U64){l.put(Push);return;} // only an interpreter counts them
   // Only std declares these. An item of the library gets a flag for them in countReferences(). A program that asks
   // itself, or through a generic function of std, is expanded in the request and says here that it needs countHeap().
   if((l.keeps()||&d-l.d<l.base)&&r==U64)for(int q=0;q<3;q++)if(q==0?l.eq(x,"heap_allocs"):q==1?l.eq(x,"buffer_copies"):l.eq(x,"heap_bytes")){
     if(!l.keeps())atomicOr(&l.r->shared->features,ReachedCounter);
     l.put(MemOp,MemHeapCount,q);return;}
   if(l.eq(x,"current_tid")&&r==U64){l.put(MemOp,MemGetTid);return;}
   if(l.eq(x,"rt_tls_addr")&&r==U64){l.put(MemOp,MemTlsAddr);return;}
   if(l.eq(x,"rt_root_addr")&&r==U64){l.put(MemOp,MemRootAddr);return;}
   // Unlocated site sentinel (0) in library code only (Mutex/lockdep; locations not reported).
   // Application calls stay refused until std.dbg and its diagnostic-callee rule are implemented.
   if(l.eq(x,"site_here")&&r==U64&&l.keeps()){l.put(Push,0,0);return;}
   if((l.eq(x,"size_of")||l.eq(x,"align_of"))&&r==U64&&d.generics==1&&bound&&bound[0]){
     emitLayout(l,bound[0],l.callSite,l.eq(x,"size_of")?LayoutSize:LayoutAlign);return;
   }
   if((l.eq(x,"type_id_lo")||l.eq(x,"type_id_hi"))&&r==U64&&d.generics==1&&bound&&bound[0]){
     emitTypeId(l,bound[0],x,l.eq(x,"type_id_hi")?1:0);return;
   }
   // Blood hashes the layout of T, so that a reloaded program with other fields does not take an old box. Only std.hot
   // can read these words, always next to the type id, and nothing reloads here: the type id separates as many types.
   if((l.eq(x,"state_abi_lo")||l.eq(x,"state_abi_hi"))&&r==U64&&l.keeps()&&d.generics==1&&bound&&bound[0]){
     emitTypeId(l,bound[0],x,l.eq(x,"state_abi_hi")?1:0);return;
   }
   l.fail(5,x);return;
 }
 // tasks.blood finds a pinned hub or wait node again by the address of its first word. A record starts one word before it.
 if(l.eq(x,"cell_load_at")&&n==1&&a==U64&&l.keeps()&&d.space==StdTasksSpace&&!d.generics&&l.nominal(r)>=0&&
   (l.eq(d.name,"cancel_hub_slot_view_at")||l.eq(d.name,"cancel_wait_node_view_at"))){l.put(Push,0,8);l.put('-',U64);return;}
 if(l.eq(x,"cell_load_at")&&n==1&&a==U64){
   int elem=bound?t.subst(r,bound):r;
   if(elem!=Bool&&!number(elem)){l.fail(5,x);return;}
   int wb=elem==Bool?1:widthOf(elem);
   bool sg=integer(elem)&&isSigned(elem);
   l.put(Push,0,0);l.put(AtomicOp,AtomicLoad,atomicMeta(wb,sg,true));return;
 }
 if(l.eq(x,"park_u32")&&n==2&&a==U64&&b==int(Num::U32)&&r==Unit){l.put(MemOp,MemFutexWait);return;}
 if(l.eq(x,"wake_one_u32")&&n==1&&a==U64&&r==Unit){l.put(MemOp,MemFutexWake,1);return;}
 if(l.eq(x,"wake_all_u32")&&n==1&&a==U64&&r==Unit){l.put(MemOp,MemFutexWake,0x7fffffffu);return;}
 if(l.eq(x,"black_box")&&n==1&&a==r)return;
 if(unwrap&&n==1){
   // A narrow store leaves the upper bytes of the word as they were, so read at the cell's width.
   int cell=bound?t.subst(r,bound):r;
   if(cell!=Bool&&!integer(cell)){l.put(Field,0);return;}
   l.put(Push,0,0);l.put(AtomicOp,AtomicLoad,atomicMeta(cell==Bool?1:widthOf(cell),cell!=Bool&&isSigned(cell),false));return;}
 if(l.eq(x,"atomic_fence")&&n==1&&r==Unit){l.put(MemOp,MemFence);return;}
 if(l.eq(x,"cpu_has")&&n==1&&a==U16&&r==Bool){l.put(Drop);l.put(Push,0,0);return;}
 // Width-sized Atomic<T> and raw-address atomic_*_at intrinsics.
 if(l.t[x].len>=7&&l.s[l.t[x].pos]=='a'&&l.s[l.t[x].pos+1]=='t'&&l.s[l.t[x].pos+2]=='o'&&
    l.s[l.t[x].pos+3]=='m'&&l.s[l.t[x].pos+4]=='i'&&l.s[l.t[x].pos+5]=='c'&&l.s[l.t[x].pos+6]=='_'){
   if(l.eq(x,"atomic_addr")&&n==1&&r==U64){
     int ty=bound?t.subst(a,bound):a;
     // std.text.zeroize and the functions that write into a string ask for this. Two owners may share the bytes of a string here, see tests/with_std/refused.
     if(l.keeps()&&d.space==StdRuntimeSpace&&l.eq(d.name,"str_slot_addr")){l.fail(23,x);return;}
     // ref/blood/std/os/fd/cpath.blood reads a finished C path through these and never writes it, so
     // a packed copy says the same. It stays until the caller returns, see regionOf.
     if(l.keeps()&&d.space==StdRuntimeSpace&&l.eq(d.name,"crypto_vec_addr")&&
        vecElement(l,ty)==Byte){l.put(Field,0);return;}
     if(l.keeps()&&d.space==StdSpace){
       // The header of a Vec is that of its buffer here: address, length and capacity.
       if(l.eq(d.name,"vec_hdr_addr")||l.eq(d.name,"bytes_vec_addr")){l.put(Field,0);return;}
       bool stack=l.eq(d.name,"fd_stack_cpath_addr"),bytes=l.eq(d.name,"fd_bytes_hdr_addr");
       if(stack||bytes){
         // cpath_in_bytes(buf, off, len) has checked the bounds and adds off to the address. buf may be a whole
         // directory, so copy only the name and its NUL, and give the address that buf would start at.
         bool name=bytes&&l.eq(l.self->name,"cpath_in_bytes")&&l.self->count==3;
         l.put(Field,0);if(stack)l.put(ViewArray);
         if(name){l.putLoad(1);l.putLoad(1);l.putLoad(2);l.put('+',U64);l.put(Push,0,1);l.put('+',U64);l.put(BufOp,BufSlice);}
         l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Push,0,8);l.put('+',U64);
         if(name){l.putLoad(1);l.put('-',U64);}
         if(bytes){l.put(Pack,1);l.put(Push,0,8);l.put('+',U64);} // the first word of the header is the address
         return;}}
     // The control bytes of ktls_send_record, finished before, and of ktls_recv, see external().
     if(l.keeps()&&d.space==StdOsSpace&&l.self->space==StdOsSpace&&l.eq(d.name,"ktls_cmsg_addr")&&
        (l.eq(l.self->name,"ktls_send_record")||l.eq(l.self->name,"ktls_recv"))){
       l.put(Field,0);l.put(ViewArray);packedOut(l);return;}
     // ref/blood/std/sys/process/linux_chdir.blood:232 writes the four bytes of an errno to a pipe from here.
     if(l.keeps()&&d.space==StdSpace&&l.eq(d.name,"fork_errno_buf_addr")&&l.nominal(ty)>=0&&l.d[l.nominal(ty)].count==4){
       int old=l.live,from=l.bind(-1,ty);l.put(Store,from);
       l.put(Push,0,8);l.put(MemOp,MemAlloc);l.put(Dup);l.put(Push);
       for(int j=3;j>=0;j--){
         if(j<3){l.put(Push,0,256);l.put('*',U64);l.put(Load,from);l.put(Field,j);l.put('+',U64);}
         else{l.put(Load,from);l.put(Field,j);}}
       l.put(MemOp,MemStoreU64);l.put(Drop);l.live=old;return;}
     bool ok=false;
     if(t.kind(ty)==ArrayOf){
       int el=t.a(ty);
       ok=(el==U64||el==I64||el==F64);
     }else{
       int decl=l.nominal(ty);
       if(decl>=0&&l.d[decl].tag==Struct){
         Decl&e=l.d[decl];
         if(t.kind(ty)==Instance&&l.eq(e.name,"Atomic")&&e.count==1){
           int inner=t.a(t.b(ty));
           ok=(inner==Bool||integer(inner)||(param(inner)&&l.keeps()&&e.space==StdSyncSpace));
         }else if(l.keeps()&&d.space==StdTasksSpace&&l.self->space==StdTasksSpace&&
                  d.file==l.self->file&&d.file==e.file&&e.space==StdTasksSpace&&
                  !m&&l.eq(owner,"all_n")&&l.eq(d.name,"par_option_addr")&&
                  l.eq(e.name,"ParOptionCell")&&e.count==1&&e.generics==1&&
                  t.kind(e.types[0])==OptionOf&&t.a(e.types[0])==Param&&
                  bound&&bound[0]==Param+1){ok=true;
         }else if(l.keeps()&&d.space==StdSyncSpace&&l.eq(d.name,"mutex_slot_addr")&&
                  e.space==StdSyncSpace&&l.eq(e.name,"MutexSlot")&&e.count==1&&e.types[0]==Param){
           ok=true;
         // The view of a shared atomic is the record of the Atomic itself.
         }else if(l.keeps()&&d.space==StdSyncSpace&&l.eq(d.name,"shared_atomic_view_addr_raw")&&syncType(l,ty,"SharedAtomicView")){ok=true;
         }else if(l.keeps()&&d.space==StdSyncSpace&&l.eq(d.name,"chan_park_node_addr")){
           // Unwinding reads the first four fields by their offsets, all u64. The rest has addresses of its own.
           ok=e.count>4;for(int j=0;j<4&&ok;j++)ok=e.types[j]==U64;
         }else if(e.count==1&&l.keeps()&&t.isSlice(e.types[0])){ok=true; // for rt_slice_mut_at
         }else if(l.keeps()&&d.space==StdTasksSpace&&(l.eq(d.name,"cancel_hub_slot_addr")||l.eq(d.name,"cancel_wait_node_addr"))){ok=true;
         }else if(!e.generics&&e.count==1){
           int f0=e.types[0];
           ok=(f0==Bool||number(f0));
         }else if(!e.generics&&e.count>1){
           ok=true;
           for(int j=0;j<e.count&&ok;j++){
             int fj=e.types[j];
             ok=(fj==U64||fj==I64||fj==F64);
           }
         }
       }
     }
     if(ok){l.put(MemOp,MemRecordAddr);return;}
     l.fail(5,x);return;
   }
   bool rawAt=l.t[x].len>=10&&l.s[l.t[x].pos+l.t[x].len-3]=='_'&&
              l.s[l.t[x].pos+l.t[x].len-2]=='a'&&l.s[l.t[x].pos+l.t[x].len-1]=='t';
   int sub=-1,need=0;
   if(l.eq(x,rawAt?"atomic_load_at":"atomic_load")){sub=AtomicLoad;need=2;}
   else if(l.eq(x,rawAt?"atomic_store_at":"atomic_store")){sub=AtomicStore;need=3;}
   else if(l.eq(x,rawAt?"atomic_swap_at":"atomic_swap")){sub=AtomicSwap;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_add_at":"atomic_fetch_add")){sub=AtomicFetchAdd;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_sub_at":"atomic_fetch_sub")){sub=AtomicFetchSub;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_and_at":"atomic_fetch_and")){sub=AtomicFetchAnd;need=3;}
   else if(l.eq(x,rawAt?"atomic_fetch_or_at":"atomic_fetch_or")){sub=AtomicFetchOr;need=3;}
   else if(l.eq(x,rawAt?"atomic_compare_exchange_at":"atomic_compare_exchange")){sub=AtomicCas;need=5;}
   if(sub>=0){
     if(n!=need){l.fail(4,x);return;}
     int elem=d.generics&&bound?bound[0]:(sub==AtomicLoad?r:b);
     if(elem!=Bool&&!integer(elem)){l.fail(4,x);return;}
     int wbytes=elem==Bool?1:widthOf(elem);
     l.put(AtomicOp,sub,atomicMeta(wbytes,elem!=Bool&&isSigned(elem),rawAt));
     return;
   }
 }
 // Only the runtime's matching raw-address signatures can use these ops.
 // A word-strided [u8] cannot be substituted for a packed byte span.
 if(l.t[x].len>=3&&l.s[l.t[x].pos]=='r'&&l.s[l.t[x].pos+1]=='t'&&l.s[l.t[x].pos+2]=='_'){
   int mem=-1,arity=0,result=Unit,last=U64;
   // The task helper adopts a complete array of single-word slots.
   // Its (data, length, capacity) descriptor begins after the Pack header.
   if(l.keeps()&&d.space==StdTasksSpace&&l.self->space==StdTasksSpace&&
      d.file==l.self->file&&!m&&n==3&&a==U64&&b==U64&&p[2]==U64&&
      t.kind(r)==BufOf&&t.a(r)==Param&&bound&&bound[0]==Param&&
      l.eq(d.name,"par_buf")&&l.eq(x,"rt_buf_from_parts")&&
      l.eq(owner,"par_slot_buf_into_vec")&&vecElement(l,l.self->ret)==Param){
     l.put(Pack,3);l.put(MemOp,MemRecordAddr);return;}
   // A job as (code, environment, its size), and (code, 0, 0) if it captures nothing. The closure
   // normally works on its parent's frame. Only thread_spawn_raw gets a proven
   // relocatable packet from the private spawn operation.
   if(l.eq(x,"rt_job_parts")){
     Function&h=*l.h;int q=t.a(r);bool triple=t.kind(r)==TupleOf;
     for(int j=0;j<3;j++){triple&=t.kind(q)==Cons&&t.a(q)==U64;q=t.b(q);}
     bool written=h.no>2&&h.ir[h.no-1].op==Pack&&h.ir[h.no-1].a==2&&h.ir[h.no-2].op==FramePtr&&h.ir[h.no-3].op==CodeAddr;
     if(!triple||q||n!=1||!t.isFn(a)||t.b(a)!=Unit||d.muts||d.moves||d.needs||d.fallible){l.fail(4,x);return;}
     if(!written){
       if(!l.keeps()||!l.rawThread(*l.self)||d.space!=StdRuntimeSpace||!l.eq(d.name,"rt_job_parts_fn")||
          !h.no||h.ir[h.no-1].op!=Load||h.ir[h.no-1].a!=0){l.fail(5,x);return;}
       // [3, complemented code, slot, entry]. Copy only the last two words.
       l.put(Field,0);l.putLoad(0);l.put(FieldAddr,1);l.put(Push,0,16);l.put(Pack,3);return;
     }
     int old=l.live,job=l.bind(-1,a);l.put(Store,job);l.put(Load,job);l.put(Field,0);
     if(l.captures){l.put(Load,job);l.put(Push,0,24);}else{l.put(Push);l.put(Push);}
     l.put(Pack,3);l.live=old;return;
   }
   if(l.eq(x,"rt_alloc")){
     if(l.keeps()&&n==1&&a==U64&&r==U64){int size=l.bind(-1,U64),to=l.bind(-1,U64);l.put(Store,size);cBlock(l,size,to);l.put(Load,to);return;}
     mem=MemAlloc;arity=1;result=U64;}
   else if(l.eq(x,"rt_free")){mem=MemFree;arity=1;}
   else if(l.eq(x,"rt_load_u8")){mem=MemLoadU8;arity=2;result=Byte;}
   else if(l.eq(x,"rt_load_u64")){mem=MemLoadU64;arity=2;result=U64;}
   else if(l.eq(x,"rt_store_u8")){mem=MemStoreU8;arity=3;last=Byte;}
   else if(l.eq(x,"rt_store_u64")){mem=MemStoreU64;arity=3;}
   else if(l.eq(x,"rt_memcpy")){mem=MemCopy;arity=5;}
   else if(l.eq(x,"rt_memmove")){mem=MemMove;arity=5;}
   else if(l.eq(x,"rt_memcmp")){mem=MemCmp;arity=3;result=I32;}
   else if(l.eq(x,"rt_atomic_load_u64")){mem=MemAtomicLoadU64;arity=2;result=U64;}
   else if(l.eq(x,"rt_atomic_store_u64")){mem=MemAtomicStoreU64;arity=3;}
   else if(l.eq(x,"rt_atomic_add_i64")){mem=MemAtomicAddI64;arity=3;result=last=I64;}
   else if(l.eq(x,"rt_str_from_parts")){mem=MemStrFromParts;arity=3;result=Str;}
   else if(l.eq(x,"rt_str_parts")){
     int q=t.a(r);bool triple=t.kind(r)==TupleOf;
     for(int j=0;j<3;j++){triple&=t.kind(q)==Cons&&t.a(q)==U64;q=t.b(q);}
     if(!triple||q){l.fail(4,x);return;}
     mem=MemStrParts;arity=1;result=r;last=Str;
   }
   else if(l.eq(x,"rt_state_get")&&n==1&&a==Byte&&r==U64){l.put(MemOp,MemStateGet);return;}
   else if(l.eq(x,"rt_state_set")&&n==2&&a==Byte&&b==U64&&r==Unit){l.put(MemOp,MemStateSet);return;}
   else if(l.eq(x,"rt_slice_ptr")&&n==1&&t.isSlice(a)&&r==U64){
     int elem=bound?t.subst(t.a(a),bound):t.a(a);
     if(elem==Byte&&l.keeps()){
       if(sliceDestination(l,d,true))return;
       if(rawBytes(l,d))return;
       if(packedInput(l,d)){
         l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Push,0,8);l.put('+',U64);return;}
     }
     // ref/blood/std/os.blood:476,493 finish writing a zero-padded key
     // before this call. Only getenv reads it, within the same frame.
     // Other byte slices may be written through the pointer or alias.
     if(elem==Byte&&l.keeps()&&!d.muts&&!d.moves&&!d.needs&&!d.fallible&&
        d.space==StdSpace&&l.self->space==StdSpace&&d.file==l.self->file&&
        l.eq(d.name,"env_u8_slice_ptr")&&
        (l.eq(l.self->name,"getenv_posix_str")||l.eq(l.self->name,"getenv_posix_bytes"))){
       l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);
       l.put(Push,0,8);l.put('+',U64);return;
     }
     if(elem==Byte&&l.keeps()&&d.file==l.self->file){if(int how=bytesThrough(l,d)){
       if(how==1){l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);l.put(Push,0,8);l.put('+',U64);}
       else l.put(MemOp,MemBufDataPtr);
       return;}}
     // sync/shared.blood:40. Only shared_borrow_raw reads through this address, as a slice of our words again.
     if(l.keeps()&&d.space==StdSyncSpace&&l.eq(d.name,"shared_slice_ptr")){l.put(MemOp,MemBufDataPtr);return;}
     // sort_unstable calls sort_unstable_u64_kind for u64, i64 and f64 only, see sl_u64_radix_kind.
     if(elem==U64||elem==I64||elem==F64||
        (param(elem)&&l.keeps()&&d.space==StdSpace&&l.self->space==StdSpace&&d.file==l.self->file&&l.eq(l.self->name,"sort_unstable_u64_kind"))){l.put(MemOp,MemBufDataPtr);return;}
     l.fail(5,x);return;
   }
   else if(l.eq(x,"rt_trap")&&n==2&&a==Byte&&b==U64&&r==Unit){l.put(MemOp,MemTrap);return;}
   if(mem<0){l.fail(5,x);return;}
   bool valid=n==arity&&result==r&&p[n-1]==last;
   for(int j=0;j<n-1;j++)valid&=p[j]==U64;
   if(!valid){l.fail(4,x);return;}
   if((mem==MemCopy||mem==MemMove)&&l.keeps()&&sliceDestination(l,d,false)){copyToWords(l);return;}
   l.put(MemOp,mem);return;
 }
 if(t.isSlice(a)){
   if(l.eq(x,"slice_len")&&n==1&&r==U64){l.put(BufOp,BufLen);return;}
   if(l.eq(x,"slice_swap")&&n==3&&b==U64&&p[2]==U64&&r==Unit){l.put(BufOp,BufSwap);return;}
   if(l.eq(x,"str_from_utf8_unchecked")&&n==1&&t.a(a)==Byte&&r==Str){
     l.put(Dup);l.put(BufOp,BufLen);l.put(BufOp,BufIntoStr);return;
   }
 }
 if(a==Str){
   if(l.eq(x,"str_len")&&n==1&&r==U64){l.put(Length);return;}
   if(l.eq(x,"str_byte")&&n==2&&b==U64&&r==Byte){l.put(RtOp,RtStrByte);return;}
   if(l.eq(x,"str_concat")&&n==2&&b==Str&&r==Str){l.put(Cat);return;}
 }
 if(l.eq(x,"str_from_char")&&n==1&&a==U32&&r==Str){l.put(RtOp,RtStrFromChar);return;}
 if(!number(a)){l.fail(5,x);return;}
 if(n==1&&number(r)){
   if(l.eq(x,"cast")){if(a!=r)l.put(Convert,a,r);return;}
   if(l.eq(x,"bitcast")&&widthOf(a)==widthOf(r)&&floating(a)!=floating(r)&&
      !isSigned(a)&&!isSigned(r))return;
 }
 int op=-1,count=2;
 if(floating(a)){
   if(a==F16){l.fail(5,x);return;}
   count=1;
   int mode=l.eq(x,a==F32?"f32_floor":"f64_floor")?0:
            l.eq(x,a==F32?"f32_ceil":"f64_ceil")?1:
            l.eq(x,a==F32?"f32_trunc":"f64_trunc")?2:-1;
   if(mode>=0&&n==1&&a==r){l.put(MemOp,MemFloatRound,mode+(a==F64?4:0));return;}
   if(l.eq(x,a==F32?"f32_abs":"f64_abs"))op=Num::Abs;
   if(l.eq(x,a==F32?"f32_sqrt":"f64_sqrt"))op=Num::Sqrt;
 }else if(a==U64&&n==2&&b==U64&&r==U64&&l.eq(x,"clmul_u64")&&(l.keeps()||&d-l.d<l.base)){l.put(MemOp,MemClmul);return;
 }else if(l.eq(x,"wrapping_add"))op=Num::WrapAdd;
 else if(l.eq(x,"wrapping_sub"))op=Num::WrapSub;
 else if(l.eq(x,"wrapping_mul"))op=Num::WrapMul;
 else if(l.eq(x,"wrapping_neg")){op=Num::WrapNeg;count=1;}
 else if(l.eq(x,"wrapping_shl"))op=Num::WrapShl;
 else if(l.eq(x,"wrapping_shr"))op=Num::WrapShr;
 else if(l.eq(x,"rotate_left"))op=Num::RotateLeft;
 else if(l.eq(x,"rotate_right"))op=Num::RotateRight;
 else if(!isSigned(a)){
   if(l.eq(x,"mul_hi"))op=Num::MulHi;
   else if(l.eq(x,"carrying_add")){op=Num::CarryingAdd;count=3;}
   else if(l.eq(x,"borrowing_sub")){op=Num::BorrowingSub;count=3;}
   else{
     count=1;
     if(l.eq(x,"leading_zeros"))op=Num::LeadingZeros;
     if(l.eq(x,"trailing_zeros"))op=Num::TrailingZeros;
     if(l.eq(x,"popcount"))op=Num::Popcount;
     if(l.eq(x,"swap_bytes"))op=Num::SwapBytes;
   }
 }
 if(op<0){l.fail(5,x);return;}
 bool valid=n==count&&(n==1||a==b);
 if(count==3){
   int pair=t.a(r),last=t.b(pair);
   valid&=n==3&&p[2]==Bool&&t.kind(r)==TupleOf&&t.a(pair)==a&&t.a(last)==Bool&&!t.b(last);
 }else valid&=r==a;
 if(!valid){l.fail(4,x);return;}
 l.put(Num::Intrinsic,a,op);
}
