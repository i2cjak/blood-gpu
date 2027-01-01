#pragma once
// Prove a refinement from the true arm of a direct unsigned comparison.
// Before the false edge is patched, Zero.a is not positive and Zero.val names the condition. Only tag
// pushes may intervene, so there is no mutation, join or call to invalidate
// the fact. Compare local ids, not spellings, and exclude indirect loads.
D __noinline__ bool Lower::guardedValue(int want,int ty){
 Decl&rule=d[want-Named];
 if(rule.tag!=Refined||rule.types[0]!=ty||!integer(ty)||isSigned(ty)||r->error)return false;
 Op*ir=h->ir;int j=h->no-1;
 if(j<4||ir[j].op!=Load)return false;
 int id=ir[j--].a;
 while(j>=3&&ir[j].op==Push)j--;
 if(j<3||ir[j].op!=Zero||ir[j].a>0||!ir[j].val)return false;
 Node&test=node(int(ir[j].val));int cmp=test.op;
 if(cmp!='<'&&cmp!='>'&&cmp!=Le&&cmp!=Ge&&cmp!=Eq&&cmp!=Ne)return false;
 if(node(test.a).op!=Var||node(test.a).b!=id+1)return false;
 if(cmp==Ne){if(ir[--j].op!=Not)return false;}
 if(j<3||ir[j-3].op!=Load||ir[j-3].a!=id||ir[j-2].op!=Push||ir[j-2].a||
    ir[j-1].op!=(cmp==Ne?Eq:cmp)||ir[j-1].a!=ty)return false;
 // Restrict the rule to self OP literal or self OP qualified numeric const.
 // Read tokens because another worker may still be resolving the rule.
 int p=rule.body,end=rule.end;
 if(p+2>=end||!eq(p,"self"))return false;
 int op=k(p+1);p+=2;
 if(k(p)=='a'){
 // Only namespace paths, never a method or a bare name that may be shadowed.
 U root=0,below=rule.inside;
 while(p+2<end&&k(p+1)=='.'&&k(p+2)=='a'){
 if(upper(p))return false;
 root=Names::extend(*this,root,p);
 if(below)below=Names::extend(*this,below,p);
 p+=2;}
 if(!root||p+1!=end)return false;
 U saved=home;home=rule.inside;
 int q=below?entry(p,0,below):-1;
 if(q<0)q=entry(p,0,root);
 home=saved;
 if(q<0||d[q].tag!=Const||d[q].ret!=ty||d[q].end!=d[q].body+1)return false;
 p=d[q].body;
 }else if(p+1!=end)return false;
 // The declaration checks the literal's type separately. Only read plain
 // decimal digits here, without emitting a temporary instruction.
 if(k(p)!='0')return false;
 Token tok=t[p];U limit=0;
 for(int z=0;z<tok.len;z++){
 unsigned digit=s[tok.pos+z]-'0';
 if(digit>9||limit>~0ull/10||(limit==~0ull/10&&digit>5))return false;
 limit=limit*10+digit;}
 U value=ir[j-2].val,lo=0,hi=~0ull;
 if(cmp==Ge||cmp==Eq)lo=value;
 if(cmp==Le||cmp==Eq)hi=value;
 if(cmp=='>'){if(value==~0ull)return false;lo=value+1;}
 if(cmp=='<'){if(!value)return false;hi=value-1;}
 bool proven=cmp==Ne?op==Ne&&value==limit:op==Ne?limit<lo||limit>hi:op==Eq?lo==hi&&lo==limit:
        op=='<'?hi<limit:op==Le?hi<=limit:op=='>'?lo>limit:op==Ge&&lo>=limit;
 if(proven){
 // Recheck by binding id when later writes (including captures) have
 // been resolved. reg is unused until allocation and cleared in close().
 h->locals[id].reg=node(test.a).pos+1;
 proofs=opened=true;}
 return proven;}
