#include <algorithm>
#include "common.cuh"
#include "literals.cuh"
#include <cub/device/device_scan.cuh>
#include <cub/device/device_radix_sort.cuh>
// Each nibble holds the image of one entry state.
using Map=unsigned;
enum State {Code,Comment,String,Escape,Expr,Inner,InnerEscape,Character,Nested,OpenSpecial,SkipSpecial,RawText,ByteText,CstrText,BlockText};
D int step(int q,char c,char next,bool escapedQuote,bool script){
 switch(q){
 case Comment:return c=='\n'||c=='\r'?Code:Comment;
 case Character:return c==39&&!escapedQuote?Code:Character;
 case String:return c=='\\'||(c=='$'&&next=='$')?Escape:c=='"'?Code:c=='$'&&next=='{'?Expr:String;
 case Escape:return String;
 case Expr:return c=='}'?String:c=='"'?Inner:Expr;
 case Inner:return c=='\\'?InnerEscape:c=='"'?Expr:Inner;
 case InnerEscape:return Inner;
 default:return script||(c=='/'&&next=='/')?Comment:c==39?Character:c=='"'?String:Code;
 }}
struct Compose{
 __host__ D Map operator()(Map a,Map b)const{
#ifdef __CUDA_ARCH__
 // Expand B to eight bytes. Every nibble in A is a valid PRMT index.
 unsigned lo=__byte_perm(b,b>>4,0x5140),hi=__byte_perm(b,b>>4,0x7362);
 unsigned x=__byte_perm(lo,hi,a)&0x07070707u;
 unsigned y=__byte_perm(lo,hi,a>>16)&0x07070707u;
 return __byte_perm(x|(x>>4),y|(y>>4),0x6420);
#else
 Map m=0;for(int q=0;q<8;q++)m|=((b>>(4*((a>>(4*q))&15)))&15)<<(4*q);return m;
#endif
 }
};
D bool bom(Source g){
 auto s=(const unsigned char*)g.s;
 return g.n>=3&&s[0]==239&&s[1]==187&&s[2]==191;}
D bool scriptStart(Source g,int i){
 return (i==0||(i==3&&bom(g)))&&g.s[i]=='#'&&g.s[i+1]=='!';}
D int advanceState(Source g,int i,int q){
 // In a valid character the only escaped apostrophe follows the opener and a single slash.
 bool escaped=g.s[i]==39&&i>=2&&g.s[i-1]==92&&g.s[i-2]==39;
 return step(q,g.s[i],g.s[i+1],escaped,scriptStart(g,i));}
// Prefix maps handle the common case without a stack. The remaining job is
// local to each interpolation. Reuse the upper 28 bits of the prefix as a stack:
// each brace stores the distance to its parent, with bit 4 marking a hole.
// Only potential dollar-openers can be read by another worker. Preserve the
// original starter predicate on those bytes, including nested dollar-openers.
D void fixHole(Source g,Map*prefix,int first){
 if(g.s[first]!='$'||g.s[first+1]!='{'||(atomicOr(prefix+first,0u)&15)!=String)return;
 int top=first+1,holes=1,q=Code;
 prefix[top]=16|Expr;
 for(int j=first+2;j<g.n;j++){
 char c=g.s[j],b=g.s[j+1];
 if(c=='$'&&b=='{'){
 // Stop at the next independent worker even on malformed input. This
 // bounds total work by the source length and prevents overlapping writes.
 if((atomicOr(prefix+j,0u)&15)==String){g.error(8,g.bytes+j);return;}
 if(q==String){
 if(j+1-top>0x7ffffff||++holes>128){g.error(8,g.bytes+j);return;}
 atomicExch(prefix+j,Map(Nested));
 ++j;prefix[j]=(unsigned(j-top)<<5)|16|Expr;top=j;q=Code;continue;}
 atomicExch(prefix+j,Map(q));
 }else prefix[j]=q;
 if(q==Code){
 if(c=='/'&&(b=='/'||b=='*')){g.error(1,g.bytes+j);return;}
 if(c==92){g.error(1,g.bytes+j);return;}
 if(c=='{'){if(j-top>0x7ffffff){g.error(8,g.bytes+j);return;}
 prefix[j]=unsigned(j-top)<<5;top=j;continue;}
 if(c=='}'){
 unsigned parent=prefix[top];
 top-=parent>>5;
 if(parent&16){
 if(!--holes)return;
 q=String;
 }
 continue;}
 }
 // Code in a hole cannot begin a script or contain a comment.
 if(q==Character){
 if(c==39&&!(g.s[j-1]==92&&g.s[j-2]==39))q=Code;
 }else if(q==Code)q=c==39?Character:c=='"'?String:Code;
 else if(q==Escape)q=String;
 else q=c==92||(c=='$'&&b=='$')?Escape:c=='"'?Code:String;
 }
 g.error(1,g.bytes+first);
}
D bool word(char c){return (c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z')||c=='_';}
D bool digit(char c){return c>='0'&&c<='9';}
#include "special.cuh"
// Whether a raw, byte, C or block string opens at i, given the state scanned with plain rules. That
// state follows a hole only roughly, so an inner string counts as code.
D bool opensSpecial(Source g,int i,int q){
 if(q!=Code&&q!=Expr&&q!=Inner)return false;
 char c=g.s[i],b=g.s[i+1],d=b?g.s[i+2]:0;
 if(c=='"')return b=='"'&&d=='"';
 if((c!='r'&&c!='b'&&c!='c')||(i&&word(g.s[i-1])))return false;
 return b=='"'||(c=='r'&&b=='#'&&(d=='"'||d=='#'));}
enum {Transitions,Holes,Openers,SpecialHoles};
KERNEL void __maxnreg__(24) maps(Source g,Map*m,int mode){
 INDEX;if(i>=g.n)return;
 // A plain run gives up at the first opener, over any error the holes around it caused.
 if(mode==Holes){
 if(opensSpecial(g,i,m[i]&15)){atomicExch(&g.r->special,1);g.error(Special,0);}
 fixHole(g,m,i);return;}
 if(mode==Openers){if(opensSpecial(g,i,m[i]&15))g.r->special=1;return;}
 if(mode==SpecialHoles){if(g.r->special)m[i]=Code;else fixHole(g,m,i);return;}
 Map a=0;for(int q=0;q<8;q++)a|=advanceState(g,i,q)<<(4*q);m[i]=a;}
// At most two probes per separator, each confined to the preceding word.
// A tuple index after a single dot must never consume the next projection.
D bool numericJoin(const char*s,int i){
 if(i<1||!digit(s[i+1]))return false;
 int j=i;
 if(s[i]=='+'||s[i]=='-'){
 if(s[i-1]!='e'&&s[i-1]!='E')return false;
 --j;
 }else if(s[i]!='.')return false;
 if(!j||!digit(s[j-1]))return false;
 while(j>0&&(digit(s[j-1])||s[j-1]=='_'))--j;
 if(!digit(s[j])||(j&&word(s[j-1])))return false;
 if(s[i]=='.'){
 while(j>0&&(s[j-1]==' '||(s[j-1]>=9&&s[j-1]<=13)))--j;
 if(j&&s[j-1]=='.'&&(j<2||s[j-2]!='.'))return false;}
 return true;}
D int pairOp(char c,char b){
 if(b=='='){switch(c){case '=':return Eq;case '!':return Ne;case '<':return Le;case '+':return PlusEq;case '-':return MinusEq;}}
 return c=='-'&&b=='>'?Arrow:c=='&'&&b=='&'?And:c=='|'&&b=='|'?Or:c=='.'&&b=='.'?Range:0;}
// Exactly three dots, which mark a C variadic parameter.
D bool dots(const Source&g,int i){return i+2<g.n&&g.s[i]=='.'&&g.s[i+1]=='.'&&g.s[i+2]=='.'&&g.s[i+3]!='.'&&(!i||g.s[i-1]!='.');}
// Whether the # at i belongs to r#name, which spells a name that may be a keyword.
D bool escapes(const char*s,int i){return i&&s[i-1]=='r'&&(i<2||!word(s[i-2]))&&word(s[i+1])&&!digit(s[i+1]);}
D bool textByte(int q,char c,char b){
 return q==Escape||q==InnerEscape||q==RawText||q==ByteText||q==CstrText||q==BlockText
  ||((q==String||q==Inner)&&c!='"'&&!(q==String&&c=='$'&&b=='{'));}
KERNEL void __maxnreg__(32) classify(Source g,Map*prefix,int*kind,int*flag){
 INDEX;if(i>=g.n)return;
 char c=g.s[i],b=g.s[i+1],p=i?g.s[i-1]:0;
 int q=prefix[i]&15,prev=i?prefix[i-1]&15:Code;
 int k=0;
 if(i==g.n-1&&q<8){int last=advanceState(g,i,q);if(last!=Code&&last!=Comment)g.error(1,g.bytes+i);}
 if((unsigned char)c>=128&&!literal::valid((const unsigned char*)g.s,i,g.n))g.error(1,g.bytes+i);
 // In ordinary ASCII code, test the exceptions together before splitting the warp by token kind.
 // Leave the first three bytes, last byte, escapes, comments, dots and possible numeric joins below.
 if((q==Code)&(prev==Code)&(i>=3)&(i+1<g.n)&(unsigned(c-1)<127)&(c!=39)&(c!=92)&(c!='#')&(c!='`')&(c!='.')&
    !((c=='r')&(b=='#'))&!((c=='/')&(b=='/'))&
    !(digit(c)&((p=='.')|(p=='+')|(p=='-')))&!(((c=='+')|(c=='-'))&digit(b))){
 if(word(c))k=word(p)?0:digit(c)?'0':'a';
 else if(c!=' '&&(c<9||c>13)){
 int left=pairOp(p,c),right=pairOp(c,b);
 if(left&&right)g.error(3,g.bytes+i);
 if(!left)k=right?right:c;}
 }else if(q==OpenSpecial)k='"';
 else if(q==SkipSpecial)k=0;
 else if(textByte(q,c,b)){
 if(!textByte(prev,p,c))k=Text;
 }else if((q==String||q==Nested)&&c=='$')k=Hole;
 else if(q==Expr&&p=='$'&&(prev==String||prev==Nested))k=0;
 else if(q==Character||scriptStart(g,i)||(i<3&&bom(g)))k=0;
 else if(q==Code&&c==39)k='0';
 else if(q==Comment||(q==Code&&c=='/'&&b=='/')||c==' '||(c>=9&&c<=13))k=0;
 else if((unsigned char)c>=128)g.error(1,g.bytes+i);
 else if((c=='r'&&b=='#'&&escapes(g.s,i+1))||(c=='#'&&p=='r'&&escapes(g.s,i)))k=0;
 else if(word(c)){if(!word(p)&&(!digit(c)||!numericJoin(g.s,i-1)))k=digit(c)?'0':'a';}
 else if((c=='.'||c=='+'||c=='-')&&numericJoin(g.s,i))k=0;
 // Overlapping operators such as === or +== are not Blood tokens.
 else if(pairOp(p,c)&&pairOp(c,b)&&!textByte(prev,p,c)){if(!dots(g,i-1))g.error(3,g.bytes+i);}
 else if(!pairOp(p,c)||textByte(prev,p,c)){k=pairOp(c,b);if(!k)k=(unsigned char)c;if(k==Range&&dots(g,i))k=Dots;
 // These three stand only in texts and comments. $ is a token, which a quote needs.
 if(c==92||c=='`'||c=='#')g.error(3,g.bytes+i);}
 if(c==0)g.error(1,g.bytes+i);
 kind[i]=k;flag[i]=!!k;}
D int delta(int k){return k=='('||k=='['||k=='{'||k==Hole?1:k==')'||k==']'||k=='}'?-1:0;}
KERNEL void compact(Source g,int*kind,int*offset,int*diff,Map*prefix){
 INDEX;if(i>=g.n)return;
 int k=kind[i],j=offset[i];diff[i]=delta(k);
 if(!i)for(int q=1;q<=Before;q++)g.t[-q]={0,0,0,-1};
 if(i==g.n-1){int nt=j+!!k;g.r->nt=nt;for(int q=0;q<After;q++)g.t[nt+q]={0,0,0,-1};}
 if(!k)return;
 int end=i+1,mate=-1;
 // A character is one Literal with its original quoted span and decoded scalar.
 if(k=='0'&&g.s[i]==39){
 end=literal::character(g.s,i,g.n,mate);
 if(end<0){g.error(1,g.bytes+i);end=i+1;}}
 else if(k=='a'||k=='0'){
 while(end<g.n){
 char c=g.s[end];
 if(!word(c)&&!(k=='0'&&!kind[end]&&(c=='.'||c=='+'||c=='-')))break;
 end++;}
 int len=end-i;
 if(k=='a'&&len<=keyword::Longest&&!digit(g.s[end-1])&&!(i>1&&g.s[i-1]=='#'&&escapes(g.s,i-1)))mate=-1-keyword::number(keyword::pack(g.s+i,len),len,g.s[i+8]);}
 else if(k=='"'&&(prefix[i]&15)==OpenSpecial){
 end=i+(int)(prefix[i]>>4);}
 else if(k==Text){
 int tq=prefix[i]&15;
 while(end<g.n&&textByte(prefix[end]&15,g.s[end],g.s[end+1]))end++;
 if(tq==RawText)mate=1;
 else if(tq==ByteText)mate=2;
 else if(tq==CstrText)mate=3;
 else for(int a=i;a<end;a++)if(g.s[a]==92){
 int scalar,next=literal::escape(g.s,a,end,scalar);
 if(next<0){g.error(1,g.bytes+a);break;}
 a=next-1;}}
 else if(k>=256)end+=k==Dots?2:1;
 g.t[j]={g.bytes+i,end-i,k,mate};}
KERNEL void keys(Source g,int*depth,int*diff,int*key,bool wide){
 INDEX;if(i>=g.n)return;
 int d=depth[i]+min(diff[i],0);
 if(d<0||(i==g.n-1&&depth[i]+diff[i]))g.error(2,g.bytes+i);
 // On the first opening that would collide with the sentinel, request
 // the same full frontend retry as a raw string. No limit on accepted depth.
 if(!wide&&d==127&&diff[i]>0){atomicExch(&g.r->special,1);g.error(Special,0);}
 key[i]=diff[i]?d:0x7fffffff;}
D bool declares(Source&g,int j){
 return g.k(j)=='a'&&((g.eq(j,W("fn"))&&g.k(j+1)!='(')||g.eq(j,W("struct"))||g.eq(j,W("enum"))||g.eq(j,W("service"))||g.eq(j,W("layer"))||
 // bundle is contextual. A binding, field or function may still be named bundle.
 (g.k(j+1)=='a'&&(g.k(j+2)=='='||g.k(j+2)=='.')&&g.eq(j,W("bundle")))||g.eq(j,W("trait"))||((g.eq(j,W("const"))||g.eq(j,W("type")))&&g.k(j+1)=='a')||g.eq(j,W("impl"))||((g.eq(j,W("test"))||g.eq(j,W("prop")))&&g.k(j+1)=='"'));}
// Service and layer operations are named functions one brace deep. They become items of
// their own, right behind their owner, so every operation is lowered by its own worker.
D bool operation(Source&g,int j){return g.eq(j,W("fn"))&&g.k(j+1)=='a';}
// A keyword right after another one is a declared name, and after '.' a path part.
KERNEL void flagHeads(Source g,int*depth,int*offset,int*head){
 INDEX;if(i>=g.n)return;
 int j=offset[i];
 int d=depth[i];
 head[i]=j<g.r->nt&&g.t[j].pos==g.bytes+i&&(d==1?operation(g,j):!d&&declares(g,j)&&!declares(g,j-1)&&g.k(j-1)!='.');}
KERNEL void gatherHeads(Source g,int*depth,int*head,int*slot,int*offset){
 INDEX;if(i>=g.n)return;
 int j=slot[i],h=head[i];
 if(i==g.n-1){g.r->nf=g.base+min(j+h,g.cap);g.r->nt+=g.from;}
 if(!h)return;
 if(j>=g.cap)g.error(5,g.bytes+i);else{int t=g.from+offset[i];g.heads[g.base+j]=depth[i]?~t:t;}}
KERNEL void linkPairs(Source g,int*sorted,int*idx){
 INDEX;if(i>=g.n||sorted[i]==0x7fffffff)return;
 int a=idx[i],k=g.k(a),j=i+delta(k);
 if(j<0||j>=g.n||sorted[i]!=sorted[j]){g.fail(2,a);return;}
 int b=idx[j],l=g.k(b);
 if(delta(k)>0&&((k=='('?')':k=='['?']':'}')!=l))g.fail(2,a);
 g.t[a].mate=g.from+b;}
void frontend(Source g,bool special){
 static Buffer tmp;
 int n=g.n,B=(n+255)/256;
 int*base=scratch.get<int>(8*size_t(n)+(special?Chunks::entries(n):0));
 Map*m=(Map*)base,*prefix=m+n;
 int*kind=base+2*n,*flag=kind+n,*off=flag+n,*diff=flag,*depth=off+n,*key=depth+n,*sorted=key+n,*idx=kind;
 size_t a=0,b=0,c=0;
 auto lex=[&](void*p){GPU(cub::DeviceScan::ExclusiveScan(p,a,m,prefix,Compose{},0x76543210u,n));};
 auto sum=[&](void*p,int*x,int*y){GPU(cub::DeviceScan::ExclusiveSum(p,b,x,y,n));};
 // The largest balanced depth key is floor(n/2)-1. Keep the all-ones
 // non-delimiter sentinel above it. Unbalanced depths are rejected in keys.
 int depthBits=special?32-__builtin_clz(unsigned(n/2+1)):7;
 auto sort=[&](void*p){GPU(cub::DeviceRadixSort::SortPairs(p,c,key,sorted,off,idx,n,0,depthBits));};
 lex(nullptr);sum(nullptr,flag,off);sort(nullptr);void*p=tmp.get<char>(std::max({a,b,c}));
 maps<<<B,256>>>(g,m,Transitions);lex(p);
 if(!special)maps<<<B,256>>>(g,prefix,Holes);
 else{
 Chunks chunks(base+8*size_t(n),n);int warps=(chunks.count+7)/8;
 maps<<<B,256>>>(g,prefix,Openers);
 maps<<<B,256>>>(g,prefix,SpecialHoles);
 splitSpecial<<<(chunks.count+63)/64,64>>>(g,chunks);
 guessSpecial<<<warps,256>>>(g,chunks,prefix);
 followSpecial<<<1,256>>>(g,chunks,prefix);
 writeSpecial<<<warps,256>>>(g,chunks,prefix);}
 profile.mark("lex");
 classify<<<B,256>>>(g,prefix,kind,flag);sum(p,flag,off);
 profile.mark("classify");
 compact<<<B,256>>>(g,kind,off,diff,prefix);sum(p,diff,depth);
 profile.mark("compact");
 keys<<<B,256>>>(g,depth,diff,key,special);sort(p);
 profile.mark("sort");
 linkPairs<<<B,256>>>(g,sorted,idx);
 profile.mark("pairs");
 int*head=diff,*slot=key;
 flagHeads<<<B,256>>>(g,depth,off,head);sum(p,head,slot);
 gatherHeads<<<B,256>>>(g,depth,head,slot,off);
 profile.mark("heads");
 GPU(cudaGetLastError());
}
