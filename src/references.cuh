#pragma once
#include "tree.cuh"
// The types, traits, consts, services and layers a declaration names. They leave no Invoke or
// Address behind, so reach.cuh cannot see them in the IR, but one that failed to compile must
// still fail whoever uses it. Only runs when std is resident: items [0,base) are std's.
// Such names start with a capital, which tells them from locals, fields and functions.
// Calls emit(declaration, first token of the path) for each one, repeats included.
template<class F> D void references(Job&g,int base,int i,F emit){
 Decl&d=g.d[i];Cursor c{g,d.begin,&d};c.enter(i);
 int level=0;
 // Each function of an extern service stands for itself, and whoever calls it refers to it.
 int end=d.tag==Service&&d.ops&&g.d[i+1].intrinsic?g.d[i+1].begin:d.end;
 for(int p=d.begin;p<end;p++){
 int k=g.k(p);
 if(k=='('||k=='['||k=='{')level++;
 if(k==')'||k==']'||k=='}')level--;
 if(k!='a'||g.k(p-1)=='.')continue;
 int first=p,last=0;Path q,above;
 bool own=d.tag==Enum&&level==1; // a variant is declared here
 for(int z=d.generic;z&&!own;z=c.nextGeneric(z))own=g.same(z,p);
 for(;;){
 if(g.upper(p)&&!own){
 int j=last&&g.upper(last)?above.find(c,last,p):q.find(c,p);
 if(j>=0&&j<base&&j!=i&&g.d[j].tag!=Fn)emit(j,first);}
 if(g.k(p+1)!='.'||g.k(p+2)!='a')break;
 own=own&&p==first&&d.tag!=Enum; // T.name is no path to a declaration
 above=q;last=p;q.add(c,p);p+=2;}}}
// Fills spans[i]={offset,count} into refs and positions (source bytes) for all items. used must be
// zero. An item takes one entry per token of its own, which leaves gaps but saves reading it twice. Only a function can
// lie inside another item, so a room of two entries per token always suffices. The items from `derived` on have the text
// of the type they were derived for. Whatever that names is asked for by the type itself, so they take none.
KERNEL void refer(Job g,int base,int derived,int2*spans,int*refs,int*positions,int*used,int room){
 INDEX+g.base;if(i>=g.r->nf)return;
 if(i>=derived){spans[i]={0,0};return;}
 int most=max(g.d[i].end-g.d[i].begin,0),from=most?atomicAdd(used,most):0,at=from;
 if(at<0||at>room-most){spans[i]={0,0};g.r->reduce(8,g.t[g.d[i].name].pos);return;}
 references(g,base,i,[&](int j,int x){
 if(at-from>=most){g.r->reduce(8,g.t[x].pos);return;} // the next entry is another item's
 refs[at]=j;positions[at++]=g.t[x].pos;});
 spans[i]={from,at-from};}
