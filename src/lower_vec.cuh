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

// A Vec owns its buffer. Project the handle once and then use ordinary slice
// reads, writable places, iteration and bounds checks, without copying data.
template<class L> D int collectionType(L&l,int list){
 if(l.types.kind(list)!=Instance)return list;
 int elem=vecElement(l,list);if(!elem)return list;
 l.emit(Field,0);return l.types.slice(elem);
}

template<class L> D __noinline__ int vecLiteral(L&l,int first,int want,int elem){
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
