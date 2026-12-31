// Writer methods. Each operand occupies one stack word, including raw floats.
 D bool signedInt(int t){return t==I64||(t>=Num::I8&&t<=Num::I32);}
 D bool fp(int t){return t==Num::F16||t==Num::F32||t==Num::F64;}
 D int bits(int t){
 return t==Byte||t==Num::I8?8:t==Num::U16||t==Num::I16?16:t==Num::U32||t==Num::I32?32:64;}
 D void extend(int t){
 switch(t){
 case Byte:ins(0x0fb6c0);break;
 case Num::U16:ins(0x0fb7c0);break;
 case Num::U32:ins(0x89c0);break;
 case Num::I8:ins(0x480fbec0);break;
 case Num::I16:ins(0x480fbfc0);break;
 case Num::I32:ins(0x4863c0);break;
 }}
 D void checkWidth(int t){
 if(bits(t)==64)return;
 if(t==Byte){ins(0x483d);word(255);require(0x76);return;}
 ins(0x4889c1);extend(t);ins(0x4839c8);require(0x74);}
 D void unary(int op,int t){
 byte(0x58);
 if(op=='~'){ins(0x48f7d0);extend(t);}
 else if(fp(t)){ins(0x480fbaF8);byte(t==Num::F16?15:t==Num::F32?31:63);} // btc
 else{ins(0x48f7d8);require(0x71);checkWidth(t);}
 byte(0x50);}
 D void xmmIn(bool single){ins(single?0x660f6ec0:0x66480f6ec0);}
 D void xmmOut(bool single){ins(single?0x660f7ec0:0x66480f7ec0);}
 D void floating(int op,bool single){
 xmmIn(single);ins(single?0x660f6ec9:0x66480f6ec9);
 if(op=='+'||op=='-'||op=='*'||op=='/'){
 byte(single?0xf3:0xf2);byte(0x0f);
 byte(op=='+'?0x58:op=='-'?0x5c:op=='*'?0x59:0x5e);byte(0xc1);xmmOut(single);
 }else if(op=='%'){
 // fprem is exact. It reduces in steps and keeps C2 set until it is done.
 int size=single?0xd9:0xdd;
 byte(0x51);byte(size);ins(0x0424);ins(0x48890424);byte(size);ins(0x0424);
 ins(0xd9f8dfe0);ins(0xf6c40475f7ddd9);byte(size);ins(0x1c24);return;
 }else{
 // Reverse operands for < and <= so unordered always fails JA/JAE.
 if(!single)byte(0x66);
 ins(op=='<'||op==Le?0x0f2ec8:0x0f2ec1);
 if(op==Eq)ins(0x0f94c00f9bc120c8); // equal and ordered
 else if(op==Ne)ins(0x0f95c00f9ac108c8);
 else ins(op==Le||op==Ge?0x0f93c0:0x0f97c0);
 ins(0x0fb6c0);}
 byte(0x50);}
 D void binary(int op,int ty){
 ins(0x5958);
 if(ty==Num::F16){
  byte(0x51);n=emitF16(*this,F16ToF32);ins(0x4189c058);
  n=emitF16(*this,F16ToF32);ins(0x89c14489c0);
  floating(op,true);
  if(op=='+'||op=='-'||op=='*'||op=='/'||op=='%'){byte(0x58);n=emitF16(*this,F32ToF16);byte(0x50);}
  return;}
 if(fp(ty)){floating(op,ty==Num::F32);return;}
 bool sign=signedInt(ty);
 switch(op){
 case '&':case '|':case '^':ins(op=='&'?0x4821c8:op=='|'?0x4809c8:0x4831c8);break;
 case Num::Shl:case Num::Shr:
 ins(0x4883f9);byte(bits(ty));require(0x72,ShiftTrap);
 ins(op==Num::Shl?0x48d3e0:sign?0x48d3f8:0x48d3e8);extend(ty);break;
 case '+':case '-':ins(op=='+'?0x4801c8:0x4829c8);require(sign?0x71:0x73);checkWidth(ty);break;
 case '*':ins(sign?0x480fafc1:0x48f7e1);require(0x71);checkWidth(ty);break;
 case '/':case '%':
 ins(0x4885c9);require(0x75,DivideTrap);
 if(sign){
 ins(0x4883f9ff75);int skip=n;byte(0);
 if(ty==I64){ins(0x4889c248f7da);require(0x71);}
 else{ins(0x483d);word(0u-(1u<<(bits(ty)-1)));require(0x75);}
 put(skip,n-skip-1);ins(0x489948f7f9);}
 else ins(0x31d248f7f1);
 if(op=='%')ins(0x4889d0);break;
 default:{
 int cc=op==Eq?4:op==Ne?5:op=='<'?(sign?12:2):op=='>'?(sign?15:7):op==Le?(sign?14:6):(sign?13:3);
 ins(0x4839c80f);byte(0x90+cc);ins(0xc00fb6c0);break;}}
 byte(0x50);}

 // Float -> integer truncates with saturation and maps NaN to zero.
 // Widen f32 exactly so all thresholds are binary64 powers of two.
 D void threshold(int exponent,bool negative=false){
 ins(0x48b9);quad((U(exponent+1023)<<52)|(U(negative)<<63));
 ins(0x66480f6ec9);ins(0x660f2ec1);}
 D void floatToInt(int to){
 int b=bits(to),ex=b-signedInt(to);
 ins(0x31c0660f2ec07a);int nan=n;byte(0);
 U high=(2ull<<(ex-1))-1;
 ins(0x48b8);quad(high);threshold(ex);byte(0x73);int hi=n;byte(0);
 if(signedInt(to)){ins(0x48b8);quad(~high);threshold(ex,true);}
 else{ins(0x31c0660fefd2);ins(0x660f2ec2);}
 byte(0x76);int lo=n;byte(0);
 if(to==U64){
 threshold(63);ins(0x7210); // below 2^63: normal signed conversion
 ins(0xf20f5cc1);ins(0xf2480f2cc0);ins(0x480fbaf83feb05);}
 ins(0xf2480f2cc0);
 put(nan,n-nan-1);put(hi,n-hi-1);put(lo,n-lo-1);}
 D void convert(int from,int to){
 byte(0x58);
 if(from==to){byte(0x50);return;}
 if(from==Num::F16){n=emitF16(*this,F16ToF32);from=Num::F32;if(to==Num::F32){byte(0x50);return;}}
 bool to16=to==Num::F16;
 bool single=to==Num::F32;
 if(fp(from)){
 if(to16){n=emitF16(*this,from==Num::F32?F32ToF16:F64ToF16);byte(0x50);return;}
 xmmIn(from==Num::F32);
 if(!fp(to)){
 if(from==Num::F32)ins(0xf30f5ac0);
 floatToInt(to);}
 else{if(from!=to)ins(single?0xf20f5ac0:0xf30f5ac0);xmmOut(single);}
 }else if(fp(to)){
 // For large u64, halve with a sticky low bit and double after rounding.
 if(from==U64){
 ins(0x4885c079);int small=n;byte(0);
 ins(0x4889c183e101);ins(0x48d1e84809c8);
 ins(single?0xf3480f2ac0:0xf2480f2ac0);ins(single?0xf30f58c0:0xf20f58c0);
 ins(0xeb05);put(small,n-small-1);}
 ins(single?0xf3480f2ac0:0xf2480f2ac0);xmmOut(single);
 if(to16)n=emitF16(*this,F64ToF16);
 }else extend(to);
 byte(0x50);}

 // Scalar std.num and std.bits intrinsics. Use baseline x86-64 instructions
 // so the generated ELF does not require BMI, LZCNT or POPCNT.
 D void intrinsic(int t,int op){
 int b=bits(t);
 if(op==Num::CarryingAdd||op==Num::BorrowingSub){
 ins(0x5a5958);ins(0x0fbae200); // pop carry, rhs, lhs; bt edx,0
 if(b==16)byte(0x66);else if(b==64)byte(0x48);
 byte((op==Num::CarryingAdd?0x10:0x18)+(b!=8));byte(0xc8); // adc/sbb
 ins(0x0f92c20fb6d2);extend(t);ins(0x5052);pack(2);return;}
 if(op==Num::WrapNeg||op>=Num::LeadingZeros)byte(0x58);
 else ins(0x5958);
 switch(op){
 case Num::WrapAdd:ins(0x4801c8);break;
 case Num::WrapSub:ins(0x4829c8);break;
 case Num::WrapMul:ins(0x480fafc1);break;
 case Num::WrapNeg:ins(0x48f7d8);break;
 case Num::WrapShl:case Num::WrapShr:
 ins(0x83e1);byte(b-1);
 ins(op==Num::WrapShl?0x48d3e0:signedInt(t)?0x48d3f8:0x48d3e8);break;
 case Num::RotateLeft:case Num::RotateRight:
 if(b==16)byte(0x66);else if(b==64)byte(0x48);
 byte(b==8?0xd2:0xd3);byte(op==Num::RotateLeft?0xc0:0xc8);break;
 case Num::MulHi:
 ins(0x48f7e1);
 if(b==64)ins(0x4889d0);else{ins(0x48c1e8);byte(b);}break;
 case Num::LeadingZeros:
 // bsr(0) has undefined destination; substitute -1 before subtraction.
 ins(0x48c7c2ffffffff);ins(0x480fbdc8480f44ca);
 byte(0xb8);word(b-1);ins(0x29c8);break;
 case Num::TrailingZeros:
 byte(0xba);word(b);ins(0x480fbcc00f44c2);break;
 case Num::Popcount:{
 ins(0x31c94885c074);int end=n;byte(0);
 int loop=n;ins(0x488d50ffffc1);ins(0x4821d075);byte(loop-n-1);
 put(end,n-end-1);ins(0x89c8);break;}
 case Num::SwapBytes:
 if(b==64)ins(0x480fc8);else if(b==32)ins(0x0fc8);else if(b==16)ins(0x86c4);break;
 case Num::Abs:ins(0x480fbaf0);byte(t==Num::F16?15:t==Num::F32?31:63);break;
 case Num::Sqrt:{
 if(t==Num::F16)n=emitF16(*this,F16ToF32);
 bool single=t!=Num::F64;xmmIn(single);
 ins(single?0xf30f51c0:0xf20f51c0);xmmOut(single);
 if(t==Num::F16)n=emitF16(*this,F32ToF16);
 break;}
 }
 extend(t);byte(0x50);}
