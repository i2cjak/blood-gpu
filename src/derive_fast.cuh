#pragma once
#include "derive_task.cuh"

// What DeriveVm::quick runs: for each place in the code of a function one instruction that does the work of the
// operations from there on, as many as fit its shape: take a value, read fields of it, calculate with it and a
// second value, then push it, store it, branch on it or return it. A place in the middle of such a run has an
// instruction of its own, so that jumps lead there as before. count says how many operations it stands for.
enum FastFrom:unsigned char { FromStack, FromLocal, FromVal, FromError, FromAddress, FromTop };
enum FastTo:unsigned char { ToStack, ToLocal, ToNothing, ToBranch, ToReturn, ToReturnOk };
enum FastMid:unsigned char {
 MidNone, MidPair, MidCompare, MidAdd, MidSub, MidAnd, MidOr, MidXor, MidGet, MidSameText, MidByte, MidLen, MidLength, MidNot, MidRef, MidPlace,
 // These do all of an operation by themselves.
 MidOut, MidInvoke, MidPack, MidCopy, MidText, MidStoreRef };
enum { FastLess=1, FastSame=2, FastMore=4 };
struct alignas(16) Fast{
 unsigned char from,field1,field2,mid,sub,to,count,second; // fields: 0 for none, else one more than the index
 unsigned short a,b,c; // places of locals: the value, the second value, the result
 unsigned short next;
 unsigned char need,pop,field3,flip;
 int target;
 U val;
};
static_assert(sizeof(Fast)==FastBytes);
// The entry before the first one of a function.
struct FastHead{int nl,no,region;};
constexpr int FastLine=128/sizeof(Fast); // a function begins with a line of the cache
constexpr int FastCopier=INT_MAX/2; // the nl of what copies a type
static_assert(sizeof(FastHead)<=sizeof(Fast));

// A literal whose text is known before the code runs, and the bytes that it takes as a length and that many bytes.
D bool plainText(const Op&o){return o.op==Bytes&&!(o.val&(ByteData|CstrData));}
D size_t textRoom(const Op&o){return 8+((size_t(unsigned(int(o.val)))+7)&~size_t(7));}
D bool fastSkips(int op){return op==HeapMark||op==HeapReset||op==HeapNop;}
// The calculation that an operation with two operands is, or MidNone.
D FastMid fastMid(const Op&o,Fast&f){
 switch(o.op){
 case RtOp:if(o.a==RtStrByte)return MidByte;if(o.a!=RtStrEq&&o.a!=RtStrNe)return MidNone;f.sub=0;f.flip=o.a==RtStrNe;return MidSameText;
 case BufOp:return o.a==BufGet?MidGet:MidNone;
 case '+':return o.a==U64?MidAdd:MidNone;
 case '-':return o.a==U64?MidSub:MidNone;
 case '&':return floating(o.a)?MidNone:MidAnd;
 case '|':return floating(o.a)?MidNone:MidOr;
 case '^':return floating(o.a)?MidNone:MidXor;
 case Eq:f.sub=FastSame;break;
 case Ne:f.sub=FastLess|FastMore;break;
 case '<':f.sub=FastLess;break;
 case '>':f.sub=FastMore;break;
 case Le:f.sub=FastLess|FastSame;break;
 case Ge:f.sub=FastMore|FastSame;break;
 default:return MidNone;}
 if(floating(o.a))return MidNone;
 f.flip=isSigned(o.a)?2:0; // 2: compare as signed numbers
 return MidCompare;}
// texts: where the val of a literal's place is the address of its text.
D Fast fastAt(const Op*ir,int no,int i,const Fast*texts){
 Fast f{};f.mid=MidOut;f.count=1;f.next=i+1;
 if(i>=no||no>65000)return f;
 auto op=[&](int k){return k<no?ir[k].op:0;};
 auto small=[](int a){return a>=0&&a<250;};
 auto local=[](int a){return a>=0&&a<2048;};
 auto given=[&](int k){return k<no&&(ir[k].op==Push||plainText(ir[k]));};
 auto value=[&](int k){return ir[k].op==Push?ir[k].val:texts[k].val;};
 const Op&u=ir[i];int k=i;
 switch(u.op){
 case Invoke:f.mid=MidInvoke;f.target=u.a;f.val=u.val;return f; // fillFast adds where the function begins
 case Pack:f.mid=MidPack;f.target=u.a;return f;
 case Copy:f.mid=MidCopy;return f;
 case StoreInd:f.mid=MidStoreRef;return f;
 case RtOp:if(u.a!=RtStrEq&&u.a!=RtStrNe&&u.a!=RtStrByte){f.mid=MidText;f.target=u.a;return f;}break;
 default:;}
 f.mid=MidNone;f.to=ToStack;
 // The value.
 bool fields=true;
 if(u.op==Jump||fastSkips(u.op)){f.from=FromVal;f.to=ToNothing;fields=false;}
 else if(u.op==Load&&local(u.a)){f.from=FromLocal;f.a=u.a;k++;}
 else if(given(i)){f.from=FromVal;f.val=value(i);k++;fields=false;}
 else if(u.op==PushError){f.from=FromError;k++;}
 else if(u.op==LocalAddr&&local(u.a)){f.from=FromAddress;f.a=u.a;k++;fields=false;}
 else if(u.op==Dup){f.from=FromTop;f.need=1;k++;}
 else{f.from=FromStack;f.need=f.pop=1;}
 const int taken=k;
 if(f.to==ToStack){
  if(fields&&op(k)==Field&&small(ir[k].a)){f.field1=ir[k++].a+1;if(op(k)==Field&&small(ir[k].a))f.field2=ir[k++].a+1;}
  if(f.from==FromLocal&&op(k)==Invoke){f.mid=MidInvoke;f.target=ir[k].a;f.val=ir[k].val;f.count=k+1-i;return f;}
  // The calculation, with an operand below it on the stack or with a second value.
  const int o=op(k);FastMid m;
  if(o==Not){f.mid=MidNot;k++;}
  else if(o==LoadInd){f.mid=MidRef;k++;}
  else if(o==Length){f.mid=MidLength;k++;}
  else if(o==FieldAddr&&small(ir[k].a)){f.mid=MidPlace;f.field3=ir[k].a+1;k++;}
  else if(o==BufOp&&ir[k].a==BufLen){f.mid=MidLen;k++;}
  else if(o&&f.from!=FromTop&&(m=fastMid(ir[k],f))!=MidNone){f.mid=m;f.pop++;f.need++;k++;}
  else if((o==Load&&local(ir[k].a))||(given(k)&&f.from!=FromVal)){
   int q=k+1;Fast g=f;
   g.second=o==Load?FromLocal:FromVal;if(o==Load)g.b=ir[k].a;else g.val=value(k);
   if(o==Load&&op(q)==Field&&small(ir[q].a))g.field3=ir[q++].a+1;
   if(q<no&&(m=fastMid(ir[q],g))!=MidNone){f=g;f.mid=m;k=q+1;}
   else if(f.from!=FromStack&&f.from!=FromTop){f=g;f.mid=MidPair;k=q;}}
  // Where it goes.
  if(k==i){f.mid=MidNone;
   if(op(k)!=Store&&op(k)!=Zero&&op(k)!=Drop&&op(k)!=Ret&&op(k)!=RetOk){f=Fast{};f.mid=MidOut;f.count=1;f.next=i+1;return f;}}
  if(f.mid!=MidPair){
   if(f.mid==MidCompare&&op(k)==Not){f.sub^=7;k++;}
   else if(f.mid==MidSameText&&op(k)==Not){f.flip^=1;k++;}
   const int z=op(k);
   if(z==Store&&local(ir[k].a)){f.to=ToLocal;f.c=ir[k++].a;}
   else if(z==Drop){f.to=ToNothing;k++;}
   else if(z==Zero){f.to=ToBranch;f.target=ir[k++].a;f.count=k-i;f.next=k;return f;}
   else if(z==Ret||z==RetOk){f.to=z==Ret?ToReturn:ToReturnOk;f.count=k+1-i;f.next=k+1;return f;}
   else if(k==i){f=Fast{};f.mid=MidOut;f.count=1;f.next=i+1;return f;}}}
 (void)taken;
 // Jumps and marks that follow are done on the way.
 int n=k-i;
 while(n<200&&k<no){
  if(ir[k].op==Jump){k=ir[k].a;n++;if(k<=i)break;} // a loop comes back to its head one by one
  else if(fastSkips(ir[k].op)){k++;n++;}
  else break;}
 f.count=n;f.next=k;return f;}
