// Width-one Tasks. Ordinary layer dispatch supplies the provider after the
// arguments. A frame is opaque outside this lowering and doubles as its token.
// The pinned cancel word holds its parent address, 0 (root) or 1 (cancelled).
struct TaskRuntime{
 Lower&l;
 D void number(U n){l.put(Push,0,n);}
 D void tls(int i){l.put(MemOp,MemTlsAddr);number(72+8*i);l.put('+',U64);} // TLS_CANCEL_CELL, TLS_CANCEL_HUB
 D void context(){
   for(int i=0;i<2;i++){tls(i);l.put(LoadInd);}
   l.put(Pack,2);}
 D void install(int token){
   for(int i=0;i<2;i++){tls(i);l.putLoad(token);l.put(Field,i);l.put(StoreInd);}}
 D void enter(int parent){
   l.putLoad(parent);l.put(Field,0);number(0);number(0x9e3779b97f4a7c15ull);
   l.put(Pack,3);l.put(MemOp,MemRecordAddr);number(0);l.put(Pack,2);}
 D void cancel(){
   int addr=l.hidden(U64);l.put(Store,addr);l.putLoad(addr);int none=l.put(Zero);
   l.putLoad(addr);number(1);l.put(StoreInd);l.patch(none);}
 D void cancelled(){
   int addr=l.hidden(U64),left=l.hidden(U64);
   l.putLoad(0);l.put(Field,0);l.put(Store,addr);number(4096);l.put(Store,left);
   int again=l.put(Load,addr),root=l.put(Zero);
   l.putLoad(left);int deep=l.put(Zero);
   l.putLoad(left);number(1);l.put('-',U64);l.put(Store,left);
   l.putLoad(addr);l.put(LoadInd);l.put(Store,addr);
   l.putLoad(addr);number(1);l.put(Eq,U64);l.put(Zero,again);
   l.patch(deep);number(1);int end=l.put(Jump);l.patch(root);number(0);l.patch(end);}
 D void deadlock(){number(21);number(0);l.put(MemOp,MemTrap);l.put(Drop);}
 D void ready(int cell){
   l.putLoad(cell);l.put(Field,0);number(1);l.put(Ne,U64);
   int ok=l.put(Zero);deadlock();l.patch(ok);}
 D void inner(int i){l.putLoad(0);l.put(Field,0);l.put(Field,i);}
 // Typed fork publishes [1, Result] over [0, inherited token]. Only a
 // published ticket may be consumed. State 2 prevents a second read.
 D void take(bool finished){
   int cell=l.hidden(U64);inner(2);l.put(Store,cell);l.putLoad(cell);int raw=l.put(Zero);
   if(finished){l.putLoad(cell);l.put(Field,0);number(1);l.put(Eq,U64);}
   else{
     ready(cell);l.putLoad(cell);l.put(FieldAddr,0);number(2);l.put(StoreInd);
     l.putLoad(cell);l.put(Field,1);}
   int end=l.put(Jump);l.patch(raw);
   if(finished)number(1);
   else{inner(3);l.put(Field,1);}
   l.patch(end);}
 D void word(int offset){l.putLoad(0);l.put(Field,0);number(offset);l.put('+',U64);}
 D void forkJob(){
   int id=l.hidden(U64);word(8);l.put(LoadInd);number(1);l.put('+',U64);l.put(Store,id);
   word(8);l.putLoad(id);l.put(StoreInd);
   l.putLoad(1);l.put(CallSlot,1,0);l.put(Drop);
   l.putLoad(0);l.put(Field,0);l.putLoad(id);number(0);
   number(1);number(0);number(0);l.put(Pack,2);l.put(Pack,2);
   l.put(Pack,4);l.put(Pack,1);}
 D void draw(){
   word(16);l.put(LoadInd);
   for(int i=0;i<3;i++){
     l.put(Dup);number(i==0?12:i==1?25:27);
     if(i==1)l.put(Num::Intrinsic,U64,Num::WrapShl);else l.put(Num::Shr,U64);
     l.put('^',U64);}
   int seed=l.hidden(U64);l.put(Store,seed);word(16);l.putLoad(seed);l.put(StoreInd);
   l.putLoad(seed);number(0x2545f4914f6cdd1dull);l.put(Num::Intrinsic,U64,Num::WrapMul);}
 D void wait(bool timed){
   cancelled();int pending=l.put(Zero);number(timed);int end=l.put(Jump);
   l.patch(pending);
   if(!timed){deadlock();number(0);}
   else{
     // Linux nanosleep writes the remaining interval back on EINTR.
     int ts=l.hidden(U64);
     l.putLoad(1);number(1000000000);l.put('/',U64);
     l.putLoad(1);number(1000000000);l.put('%',U64);
     l.put(Pack,2);l.put(FieldAddr,0);l.put(Store,ts);
     int again=l.put(Load,ts);l.putLoad(ts);l.put(RtOp,RtSyscall,(U(2)<<32)|35);
     number(U(-4));l.put(Ne,U64);l.put(Zero,again);cancelled();}
   l.patch(end);}
 D __noinline__ void body(Decl&d){
   int x=d.member?d.member:d.name;
   if(d.member&&l.eq(d.name,"Task")){
     if(l.eq(x,"id")){inner(1);number(0x3fffffffffffffffull);l.put('&',U64);return;}
     if(l.eq(x,"cancel")){inner(0);cancel();take(false);l.put(Drop);number(0);return;}
     take(l.eq(x,"is_finished"));
     if(l.eq(x,"join_ok")){l.put(Dup);l.put(Field,0);int ok=l.put(Zero);
       // task_unreachable calls task_box_check(false), violating requires ok.
       number(5);number(0);l.put(MemOp,MemTrap);l.put(Drop);l.patch(ok);l.put(Field,1);}
     return;}
   if(l.eq(x,"scope_enter"))enter(0);
   else if(l.eq(x,"scope_context")){
     context();l.putLoad(0);l.put(Field,0);int none=l.put(Zero);
     int next=l.hidden(U64);l.putLoad(0);l.put(Field,1);l.put(Store,next);install(next);l.patch(none);}
   else if(l.eq(x,"token"))l.putLoad(0);
   else if(l.eq(x,"scope_exit")||l.eq(x,"cancel")){l.putLoad(0);l.put(Field,0);cancel();number(0);}
   else if(l.eq(x,"is_cancelled"))cancelled();
   else if(l.eq(x,"wait")||l.eq(x,"wait_timeout"))wait(d.count==2);
   else if(l.eq(x,"fork"))forkJob();
   else if(l.eq(x,"join_raw")){take(false);l.put(Drop);number(0);}
   else if(l.eq(x,"join")){
     int cell=l.hidden(U64);l.putLoad(1);l.put(Field,0);l.put(Store,cell);
     l.putLoad(cell);int raw=l.put(Zero);ready(cell);l.patch(raw);number(0);}
   else if(l.eq(x,"yield_now"))draw();
   else if(l.eq(x,"width"))number(1);
   else if(l.eq(x,"carrier_limit"))number(l.d[d.owner].member?64:1);
   else l.fail(5,x);}
};

// Blood splits workers into at most 64 runs. Deterministic finishes each
// inline fork before the caller handles run zero. Splitting into 64 even
// for n<64 gives the same ranges followed by empty runs, which we skip.
D __noinline__ void parallelForTasks(Lower&l){
 TaskRuntime rt{l};
 auto num=[&](U n){rt.number(n);};
 int parent=l.hidden(U64),frame=l.hidden(U64),child=l.hidden(U64);
 int run=l.hidden(U64),at=l.hidden(U64),end=l.hidden(U64),size=l.hidden(U64),extra=l.hidden(U64);
 l.putLoad(0);int empty=l.put(Zero);
 rt.context();l.put(Store,parent);rt.enter(parent);l.put(Store,frame);
 l.putLoad(0);num(64);l.put('/',U64);l.put(Store,size);
 l.putLoad(0);num(64);l.put('%',U64);l.put(Store,extra);
 // Start after the first run, wrapping to zero after the last.
 l.putLoad(size);l.putLoad(extra);num(0);l.put(Ne,U64);l.put('+',U64);l.put(Store,at);
 num(1);l.put(Store,run);
 int top=l.put(Load,at);l.putLoad(0);l.put(Eq,U64);int more=l.put(Zero);
 num(0);l.put(Store,at);num(0);l.put(Store,run);l.patch(more);
 l.putLoad(at);l.putLoad(size);l.put('+',U64);
 l.putLoad(run);l.putLoad(extra);l.put('<',U64);l.put('+',U64);l.put(Store,end);
 rt.enter(frame);l.put(Store,child);rt.install(child);
 int next=l.put(Load,at);l.putLoad(1);l.put(CallSlot,2,0);l.put(Drop);
 l.putLoad(at);num(1);l.put('+',U64);l.put(Store,at);
 l.putLoad(at);l.putLoad(end);l.put(Eq,U64);l.put(Zero,next);
 rt.install(parent);l.putLoad(child);l.put(Field,0);rt.cancel();
 l.putLoad(run);int done=l.put(Zero);
 l.putLoad(run);num(1);l.put('+',U64);l.put(Store,run);l.put(Jump,top);
 l.patch(done);l.putLoad(frame);l.put(Field,0);rt.cancel();l.patch(empty);num(0);}
