#pragma once
// The system programs are compiled for is always Linux. std asks for it with intrinsics.
D __noinline__ bool Lower::targetIntrinsic(int x,int ret){
 bool linux=eq(x,"target_linux");
 if(linux?ret==Bool:eq(x,"target_os")?ret==Byte:eq(x,"target_os_enum")&&nominal(ret)>=0){emit(Push,0,linux);return true;} // Os.Linux is 0
 if(eq(x,"now_ns")&&ret==U64){emit(RtOp,RtClockMonoNs);return true;}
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
 if(v.op==Is&&node(v.b).op==PatVariant&&eq(a.pos,"target"))return eq(node(v.b).pos,"Linux");
 return -1;}
