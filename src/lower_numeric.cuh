#pragma once
// The receiver is already on the operand stack. Keep name matching out of
// Lower::call so ordinary function calls need no scalar method lookup.
D __noinline__ int numericMethod(Lower&l,int ty,int name,int arg){
 int op=-1,arity=0;
 if(floating(ty)){
   if(l.eq(name,"to_bits")&&!arg)return ty==F16?U16:ty==F32?U32:U64;
   if(l.eq(name,"sqrt"))op=Num::Sqrt;
   else if(l.eq(name,"abs"))op=Num::Abs;
 }else{
   if(l.eq(name,"wrapping_add"))op=Num::WrapAdd;
   else if(l.eq(name,"wrapping_sub"))op=Num::WrapSub;
   else if(l.eq(name,"wrapping_mul"))op=Num::WrapMul;
   else if(l.eq(name,"rotate_left"))op=Num::RotateLeft;
   else if(l.eq(name,"rotate_right"))op=Num::RotateRight;
   if(op>=0)arity=1;
   else if(!isSigned(ty)){
     if(l.eq(name,"leading_zeros"))op=Num::LeadingZeros;
     else if(l.eq(name,"trailing_zeros"))op=Num::TrailingZeros;
     else if(l.eq(name,"popcount"))op=Num::Popcount;
     else if(l.eq(name,"swap_bytes"))op=Num::SwapBytes;
     else if(l.eq(name,"mul_hi")){op=Num::MulHi;arity=1;}
     else if(l.eq(name,"carrying_add")){op=Num::CarryingAdd;arity=2;}
     else if(l.eq(name,"borrowing_sub")){op=Num::BorrowingSub;arity=2;}
   }
 }
 if(op<0)return 0; // perhaps std has it
 for(int i=0;i<arity;i++){
   if(!arg){l.fail(4,name);return Bottom;}
   l.lower(arg,i==0?ty:Bool);
   arg=l.node(arg).next;
 }
 if(arg){l.fail(4,name);return Bottom;}
 l.emit(Num::Intrinsic,ty,op);
 if(arity!=2)return ty;
 int tail=l.types.make(Cons,Bool);
 int head=tail?l.types.make(Cons,ty,tail):0;
 int pair=head?l.types.make(TupleOf,head):0;
 if(!pair)l.fail(8,name);
 return pair;
}
