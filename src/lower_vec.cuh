#pragma once
// Only the upstream Vec<T> shape supports list syntax. An unrelated user's
// struct named Vec is an ordinary struct, even if it has a field called items.
template<class L> D __noinline__ int vecElement(L&l,int ty){
 if(l.types.kind(ty)!=Instance)return 0;
 int id=l.types.a(ty)-Named;if(id<0||id>=l.r->nf)return 0;
 Decl&v=l.d[id];
 if(v.tag!=Struct||v.space!=StdSpace||v.generics!=1||v.count!=1||
    !l.eq(v.name,"Vec")||!l.eq(v.fields[0],"items")||
    l.types.kind(v.types[0])!=BufOf||l.types.a(v.types[0])!=Param)return 0;
 return l.types.a(l.types.b(ty));
}

// Bytes lends its initialized prefix to a slice parameter. Unlike Vec
// it does not support indexing, iteration, or literals on the owner itself.
constexpr U StdBytesSpace=spaceOf("std.bytes");
template<class L> D __noinline__ bool bytesOwner(L&l,int ty){
 if(ty<Named||ty>=Named+l.r->nf)return false;
 Decl&v=l.d[ty-Named];
 return v.tag==Struct&&v.space==StdBytesSpace&&!v.generics&&v.count==2&&
        l.eq(v.name,"Bytes")&&l.eq(v.fields[0],"data")&&l.eq(v.fields[1],"len")&&
        l.types.kind(v.types[0])==BufOf&&l.types.a(v.types[0])==Byte&&v.types[1]==U64;
}

template<class L> D __noinline__ void bytesView(L&l,int ty){
 // Evaluate the owner once. data.len is capacity, so slice data[0..len].
 int owner=l.hidden(ty);
 l.emit(Dup);l.emit(Store,owner);l.emit(Field,0);l.emit(Push);
 l.emit(Load,owner);l.emit(Field,1);l.emit(BufOp,BufSlice);
}

// A Vec owns its buffer. Project the handle once and then use ordinary slice
// reads, writable places, iteration and bounds checks, without copying data.
template<class L> D int collectionType(L&l,int list){
 if(l.types.kind(list)!=Instance)return list;
 int elem=vecElement(l,list);if(!elem)return list;
 l.emit(Field,0);return l.types.slice(elem);
}

template<class L> D __noinline__ int vecLiteral(L&l,int first,int want,int elem){
 if(elem<0){l.emit(BufOp,BufNew);return want;}
 // Vec itself is not linear. Even [] must trigger the ownership pass
 // for a task list, which must be drained on every path.
 if(l.linear(elem))l.h->owns=1;
 int count=0;
 for(int j=first;j&&!l.r->error;j=l.node(j).next){
   l.consume(j,elem);count++;
 }
 // Fresh packed words already have the required layout. ViewArray builds
 // {data,len,cap} and the outer record owns this handle as its items field.
 if(count){l.emit(Pack,count);l.emit(ViewArray);}
 else l.emit(BufOp,BufNew);
 l.emit(Pack,1);return want;
}

// The Vec of std, or -1. No token of the program has to spell its name.
template<class L> D __noinline__ int vecItem(L&l){
 for(int level=0;level<l.names.levels();level++)for(unsigned p=Names::spelled("Vec",3,StdSpace);;p++){
   int j=l.names.at(level,p);if(j<0)break;
   auto&v=l.d[j];if(v.owner<0&&v.tag==Struct&&v.space==StdSpace&&!v.member&&l.eq(v.name,"Vec"))return j;
 }
 return -1;
}

// [e for p in xs if c] fills a new Vec. The loop is an ordinary one, and Grow pushes the items.
template<class L> D __noinline__ int gather(L&l,const Node&v,int want){
 int old=l.live,elem=vecElement(l,want),slot=l.bind(-1,U64);
 auto&grow=l.node(v.b);grow.b=slot+1;grow.c=elem?elem:l.types.elem(want);
 l.emit(BufOp,BufNew);l.emit(Store,slot);
 l.lower(v.a,Bottom);l.emit(Drop);
 l.emit(Load,slot);l.emit(Pack,1);l.live=old;
 if(elem)return want;
 int made=vecItem(l);
 elem=grow.c?grow.c:l.node(grow.a).ty;
 if(made<0||!elem||elem==Bottom){l.fail(4,v.pos);return Bottom;}
 return l.instance(made,&elem,v.pos);
}
template<class L> D __noinline__ int grow(L&l,const Node&v){
 l.emit(Load,v.b-1);l.pending++;
 int ty=l.consume(v.a,v.c);l.pending--;
 l.emit(BufOp,BufPush);return ty==Bottom?Bottom:Unit;
}
