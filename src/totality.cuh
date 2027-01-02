#pragma once
// Direct-call proofs for rules. Each call adds a reverse edge into the caller's
// pc scratch. No proof for a cycle can start, even if that cycle has an exit.
struct Proof{
 U callers,work;
 int missing,start;
};
// predicate_read in compiler/check/contracts/requires.blood, Law context.
// Intrinsics have no function body. Check the declaration once, never the call site.
__device__ __constant__ char lawReads[][24]={
 "str_len","slice_len","buf_len","str_byte","buf_get",
 "str_slice","slice_sub","lend","load_u32_le","load_u64_le",
 "popcount","leading_zeros","trailing_zeros","swap_bytes","rotate_left",
 "rotate_right","wrapping_add","wrapping_sub","wrapping_mul","mul_hi",
 "clmul_u64","compress_bits","expand_bits","crc32c_raw_u64","carrying_add",
 "borrowing_sub","simd_load","simd_load_slice","simd_lane","simd_movemask",
 "simd_from_bitmask","simd_splat","simd_select","simd_swizzle","simd_alignr",
 "simd_fma","simd_sat_add","simd_sat_sub","simd_reduce_add","simd_popcount",
 "simd_from_array","simd_to_array","simd_udot","simd_sdot","simd_usdot",
 "simd_compress","simd_madd","simd_widen_u8","simd_widen_i8","buf_slice",
};
D bool lawIntrinsic(Job&g,int token){
 for(auto&name:lawReads)if(g.eq(token,name))return true;
 return false;}
D int lawTarget(Node v){
 return v.op==Call&&v.b!=-1?v.c-1:-1;}
D bool lawUnsafe(Job&g,Function&f,Node v){
 switch(v.op){
 case While:case Loop:case Assert:case Closure:case Fail:case Try:case Propagate:
 case TaskGroup:case TaskTimeout:case TaskScope:case TaskFork:case Provide:case Show:case Cat:case CallOf:return true;
 case Part:return v.c!=0;
 case Call:return v.c==0&&(v.ty==F32||v.ty==F64);
 case Eq:case Ne:return v.a>0&&g.types.kind(f.tree[v.a].ty)==TupleOf;
 default:return false;}}
D bool lawClause(const Decl&d,int x){
 return d.tag==Refined||(d.rules&&x>=d.rules&&x<d.body);}
// Seed the walk from clauses only. A function can be both a root and
// another rule's helper. Only its first claimant examines the entire body.
// Until lawEdges, missing is the next link in that claimant's work list.
KERNEL void lawReach(Job g,Proof*proof){
 INDEX+g.base;if(i>=g.r->nf||g.r->error)return;
 if(!g.d[i].rules&&g.d[i].tag!=Refined)return;
 int top=-1,here=i;bool clause=true;
 for(;;){
 Function&f=g.f[here];Decl&d=g.d[here];
 if(f.root)for(int j=1;j<=f.nn;j++){
 Node v=f.tree[j];int dest=lawTarget(v);
 if(dest<g.base||dest>=g.r->nf||(clause&&!lawClause(d,v.pos)))continue;
 if(g.d[dest].tag==Enum)continue;
 if(!atomicCAS(&proof[dest].start,0,-1)){
 proof[dest].missing=top;top=dest;}}
 if(top<0)return;
 here=top;top=proof[here].missing;clause=false;}}
KERNEL void lawEdges(Job g,Proof*proof){
 INDEX+g.base;if(i>=g.r->nf||g.r->error)return;
 // A retained library is certified once for all future clients.
 if(!g.keeps()&&!proof[i].start)return;
 proof[i].start=0;proof[i].work=1;
 Decl&d=g.d[i];Function&f=g.f[i];
 if(d.tag==Fn&&d.intrinsic){
 proof[i].missing=(g.keeps()&&d.failure)||!lawIntrinsic(g,d.intrinsic);
 proof[i].start=!proof[i].missing;return;}
 if(!d.code()||(g.keeps()&&d.failure)||!f.root||d.io||d.needs||d.fails){proof[i].missing=1;return;}
 // Convert records the underlying numeric types, including for refined
 // operands. A signed destination needs an extra bit for unsigned input.
 for(int j=0;j<f.no;j++)if(f.ir[j].op==Convert){
 int a=f.ir[j].a,b=int(f.ir[j].val);
 if(!integer(a)||!integer(b)||(isSigned(a)&&!isSigned(b))||
    widthOf(a)+int(!isSigned(a)&&isSigned(b))>widthOf(b)){
 proof[i].missing=1;return;}}
 int count=0;bool invalid=false;
 for(int j=1;j<=f.nn;j++){
 Node v=f.tree[j];if(lawUnsafe(g,f,v)){invalid=true;break;}
 int callee=lawTarget(v);
 if(callee<0||callee>=g.r->nf||g.d[callee].tag==Enum)continue;
 if(callee<g.base){invalid|=proof[callee].missing!=0;
 proof[i].work+=min(65ull,proof[callee].work);continue;}
 // Two words per node fit by Shape::ops >= 2*Shape::nodes.
 U link=atomicExch(&proof[callee].callers,U(i)<<32|unsigned(j));
 f.pc[2*j-1]=int(link);f.pc[2*j]=int(link>>32);count++;}
 proof[i].missing=count+int(invalid);
 proof[i].start=!count&&!invalid;}
KERNEL void lawLeaves(Job g,Proof*proof){
 INDEX+g.base;if(i>=g.r->nf||g.r->error||!proof[i].start)return;
 // Only the lane discharging the last obligation may push a caller.
 // Use its own stack, so no warp has to wait for another block to run.
 int top=i;
 while(top>=0){
 int here=top;top=here==i?-1:g.f[here].pc[0];
 for(U edge=proof[here].callers;edge;){
 int caller=edge>>32,j=int(edge);
 int*pc=g.f[caller].pc;
 edge=U(unsigned(pc[2*j]))<<32|unsigned(pc[2*j-1]);
 // Bound the size of the expanded proof. The last contributor acquires
 // every preceding update before it forwards the sum to the next level.
 atomicAdd(&proof[caller].work,min(65ull,proof[here].work));
 if(cuda::atomic_ref<int,cuda::thread_scope_device>(proof[caller].missing)
    .fetch_sub(1,cuda::memory_order_acq_rel)==1){
 pc[0]=top;top=caller;}}}}
// query/stage/types/law.blood: one cache per owner, consulted before
// the depth and step limits. Only acyclic, certified bodies reach here.
// A fixed pool of lanes bounds temporary storage even on huge packages.
struct LawWalk{int seen[1024],owner[64],next[64];};
D __noinline__ int lawBudget(const Function*func,const Decl*decl,int nf,int root,LawWalk&w){
 for(int i=0;i<1024;i++)w.seen[i]=-1;
 int depth=0,steps=0,here=root,j=1,at=0;
 for(;;){
 const Function&f=func[here];
 if(j>f.nn){
 if(!depth)return 0;
 depth--;here=w.owner[depth];j=w.next[depth];continue;}
 Node v=f.tree[j++];int dest=lawTarget(v);
 if(dest<0||dest>=nf||decl[dest].tag==Enum)continue;
 if(!depth){if(!lawClause(decl[root],v.pos))continue;at=v.pos;}
 unsigned k=(unsigned(dest)*2654435769u)>>22;
 while(w.seen[k]>=0&&w.seen[k]!=dest)k=(k+1)&1023;
 if(w.seen[k]==dest)continue;
 if(depth==64||steps==512)return at;
 w.seen[k]=dest;steps++;
 w.owner[depth]=here;w.next[depth]=j;depth++;
 here=dest;j=1;}}
D void lawResult(Job g,Proof*proof,int i,LawWalk*walk){
 Decl&d=g.d[i];if(!d.rules&&d.tag!=Refined)return;
 Report report;if(!g.worker(report))return;
 if(g.keeps()){if(d.failure)return;report.own=&d.failure;}
 Function&f=g.f[i];if(!f.root)return;
 int first=0;U work=0;
 for(int j=1;j<=f.nn;j++){
 Node v=f.tree[j];
 if(!lawClause(d,v.pos))continue;
 int callee=lawTarget(v);
 bool bad=false;
 if(callee>=0&&callee<g.r->nf&&g.d[callee].tag!=Enum){
 bad=proof[callee].missing||(d.tag==Refined&&g.d[callee].generics);
 work+=min(65ull,proof[callee].work);}
 if(bad||((v.op==Eq||v.op==Ne)&&lawUnsafe(g,f,v)))
 if(!first||v.pos<first)first=v.pos;}
 if(!first&&work>64&&walk)first=lawBudget(g.f,g.d,g.r->nf,i,*walk);
 if(first)g.fail(19,first);}
KERNEL void lawResults(Job g,Proof*proof,LawWalk*walk){
 INDEX;
 for(int j=g.base+i;j<g.r->nf;j+=blockDim.x*gridDim.x)
 lawResult(g,proof,j,walk?walk+i:nullptr);}
inline void checkLaws(Job g,int count){
 static Buffer storage;
 Proof*p=storage.grow<Proof>(g.base+count,g.base);
 GPU(cudaMemset(p+g.base,0,sizeof(Proof)*count));
 int blocks=(count+63)/64;
 if(g.base)lawReach<<<blocks,64>>>(g,p);
 lawEdges<<<blocks,64>>>(g,p);
 lawLeaves<<<blocks,64>>>(g,p);
 static Buffer pool;
 int groups=std::min(blocks,64);
 LawWalk*walk=g.base+count>64?pool.get<LawWalk>(groups*64):nullptr;
 lawResults<<<groups,64>>>(g,p,walk);}
