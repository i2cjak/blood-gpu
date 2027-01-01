#pragma once
// Width-sized x86-64 atomic operations (AtomicOp = 810) for std.sync.Atomic<T> and std.rt.atomic_*_at.
// Supports 1/2/4/8-byte signed/unsigned/bool cells, wrapping at T's width and canonicalizing to 64-bit.
// Pass Writer by value and return n so generate/publish keep 0 GPU stack frames & 0 spills.

enum {
 AtomicOp = 810,
 AtomicLoad = 0,      // (target, order) -> T
 AtomicStore = 1,     // (target, val, order) -> 0
 AtomicSwap = 2,      // (target, val, order) -> T
 AtomicFetchAdd = 3,  // (target, val, order) -> T
 AtomicFetchSub = 4,  // (target, val, order) -> T
 AtomicFetchAnd = 5,  // (target, val, order) -> T
 AtomicFetchOr = 6,   // (target, val, order) -> T
 AtomicCas = 7,       // (target, exp, des, ok_ord, fail_ord) -> packed (prev, won) tuple
};

__host__ __device__ constexpr U atomicMeta(int widthBytes,bool isSigned,bool isRawAt){
 return (U)(widthBytes&15)|((U)(isSigned?1:0)<<4)|((U)(isRawAt?1:0)<<5);
}

template<class W> D __forceinline__ void atomicExtend(W&w,int width,bool sign){
 if(width==1)w.ins(sign?0x480fbec0:0x0fb6c0);
 else if(width==2)w.ins(sign?0x480fbfc0:0x0fb7c0);
 else if(width==4)w.ins(sign?0x4863c0:0x89c0);
}

template<class W> D __forceinline__ void atomicLoadRcx(W&w,int width,bool sign){
 if(width==1)w.ins(sign?0x480fbe01:0x0fb601);
 else if(width==2)w.ins(sign?0x480fbf01:0x0fb701);
 else if(width==4)w.ins(sign?0x486301:0x8b01);
 else w.ins(0x488b01);
}

template<class W> D __forceinline__ void atomicCmpxchgRcxR8(W&w,int width){
 if(width==1)w.ins(0xf0440fb001);
 else if(width==2)w.ins(0x66f0440fb101);
 else if(width==4)w.ins(0xf0440fb101);
 else w.ins(0xf04c0fb101);
}

// std.sync takes an Atomic apart without knowing its width, so the word of a cell must be its value.
// Writing a narrow signed cell can leave the sign above it wrong. Put it right, and retry if another
// thread wrote in between. The cell itself never changes here. Clobbers rax and r8.
template<class W> D __forceinline__ void atomicSettle(W&w,int width,bool sign){
 if(!sign||width==8)return;
 int loop=w.n;
 w.ins(0x488b01);                          // mov rax, [rcx]
 w.ins(width==1?0x4c0fbec0:width==2?0x4c0fbfc0:0x4c63c0); // movsx r8, al/ax/eax
 w.ins(0x4c39c0);w.ins(0x7407);            // cmp rax, r8; je done
 atomicCmpxchgRcxR8(w,8);w.byte(0x75);w.byte(loop-w.n-1); // jne loop
}

template<class W> D int emitAtomic(W w,int sub,U meta){
 int width=(int)(meta&15);
 bool sign=(meta>>4)&1;
 bool rawAt=(meta>>5)&1;
 switch(sub){
 case AtomicLoad:
  w.ins(0x5859);                           // pop rax(order), pop rcx(target)
  if(!rawAt)w.ins(0x4883c108);             // add rcx, 8
  atomicLoadRcx(w,width,sign);
  w.byte(0x50);break;
 case AtomicStore:
 case AtomicSwap:
  w.ins(0x585a59);                         // pop rax(order), pop rdx(val), pop rcx(target)
  if(!rawAt)w.ins(0x4883c108);
  if(width==1)w.ins(0x8611);
  else if(width==2)w.ins(0x668711);
  else if(width==4)w.ins(0x8711);
  else w.ins(0x488711);
  if(!rawAt)atomicSettle(w,width,sign);
  if(sub==AtomicStore){w.ins(0x6a00);}
  else{w.ins(0x4889d0);atomicExtend(w,width,sign);w.byte(0x50);}
  break;
 case AtomicFetchAdd:
 case AtomicFetchSub:
  w.ins(0x585a59);                         // pop rax(order), pop rdx(val), pop rcx(target)
  if(!rawAt)w.ins(0x4883c108);
  if(sub==AtomicFetchSub)w.ins(0x48f7da);  // neg rdx
  if(width==1)w.ins(0xf00fc011);
  else if(width==2)w.ins(0x66f00fc111);
  else if(width==4)w.ins(0xf00fc111);
  else w.ins(0xf0480fc111);
  if(!rawAt)atomicSettle(w,width,sign);
  w.ins(0x4889d0);atomicExtend(w,width,sign);w.byte(0x50);
  break;
 case AtomicFetchAnd:
 case AtomicFetchOr:{
  w.ins(0x585a59);                         // pop rax(order), pop rdx(val), pop rcx(target)
  if(!rawAt)w.ins(0x4883c108);
  atomicLoadRcx(w,width,false);
  int loop=w.n;
  w.ins(0x4989c0);                         // mov r8, rax
  w.ins(sub==AtomicFetchAnd?0x4921d0:0x4909d0); // and/or r8, rdx
  atomicCmpxchgRcxR8(w,width);
  w.byte(0x75);w.byte(loop-w.n-1);         // jne loop
  atomicExtend(w,width,sign);w.byte(0x50);
  if(!rawAt)atomicSettle(w,width,sign);
  break;}
 case AtomicCas:
  w.ins(0x58584158);w.ins(0x5859);         // pop fail, ok, r8(des), rax(exp), rcx(target)
  if(!rawAt)w.ins(0x4883c108);
  atomicCmpxchgRcxR8(w,width);
  w.ins(0x0f94c20fb6d2);                   // sete dl; movzx edx, dl (won)
  atomicExtend(w,width,sign);              // rax = prev
  if(!rawAt&&sign&&width<8){w.byte(0x50);atomicSettle(w,width,sign);w.byte(0x58);}
  w.ins(0x4c89f94983c718);w.bump();        // rcx=r15; r15+=24; bump()
  w.ins(0x48c70102000000);                 // mov qword [rcx], 2
  w.ins(0x4889410848895110);               // mov [rcx+8],rax; mov [rcx+16],rdx
  w.byte(0x51);break;                      // push rcx
 default:w.ins(0x0f0b);break;
 }
 return w.n;
}
