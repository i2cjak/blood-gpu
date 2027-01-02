#pragma once
// Slice and buffer elements occupy one word each. Packed str and raw
// memory operations use MemOp instead. ByteOp.val is the width in bytes.
enum { ByteOp=800, ByteRead=0, ByteWrite, ByteZero };

template<class L> D __noinline__ bool lowerBytes(L&l,Decl&d,int x,int bufferKind){
 if(!d.count)return false;
 int src=d.types[0];
 bool slice=l.types.isSlice(src);
 if(!slice&&l.types.kind(src)!=bufferKind)return false;
 int op=ByteWrite,width=0;
 if(l.eq(x,"load_u32_le")){op=ByteRead;width=4;}
 else if(l.eq(x,"load_u64_le")){op=ByteRead;width=8;}
 else if(l.eq(x,"store_u16_le"))width=2;
 else if(l.eq(x,"store_u32_le"))width=4;
 else if(l.eq(x,"store_u64_le"))width=8;
 else if(l.eq(x,"volatile_zero_bytes"))op=ByteZero;
 else return false;
 int scalar=width==8?U64:width==4?int(Num::U32):int(Num::U16);
 bool valid=l.types.a(src)==Byte&&!d.needs&&!d.moves&&!d.fallible&&!d.generics&&
            !d.bounds&&!d.io&&d.muts==(op!=ByteRead);
 if(op==ByteZero)valid&=slice&&d.count==1&&d.ret==Unit;
 else if(op==ByteRead)valid&=slice&&d.count==2&&d.types[1]==U64&&d.ret==scalar;
 else valid&=d.count==3&&d.types[1]==U64&&d.types[2]==scalar&&d.ret==Unit;
 if(op==ByteZero)atomicOr(&l.self->flags,int(Wipes));
 if(!valid)l.fail(4,x);
 else l.emit(ByteOp,op,width);
 return true;
}
