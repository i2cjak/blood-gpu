#pragma once
// Exact lexing for files with raw, byte, C or block strings, whose spans the packed state
// maps cannot follow. The source splits after newlines. Each chunk guesses that it
// starts in code and scans until it is back in code exactly at a later chunk's start.
// Chunk 0 starts correctly, so every chunk reached from it did too. The others are overwritten.
struct Chunks{
 int*start,*next,*live,*stack,count,size;
 static int entries(int n){return 132*split(n);}
 static int split(int n){int size=width(n);return (n+size-1)/size;}
 static int width(int n){return std::max(256,(n+4095)/4096);}
 Chunks(int*p,int n):start(p),next(p+split(n)),live(next+split(n)),stack(live+split(n)),count(split(n)),size(width(n)){}
};
// Most reads are of the next byte, so keep the last eight in a register.
struct Window{
 const char*p;int at=-1;U word=0;
 D char operator[](int i){
 if(i>>3!=at){at=i>>3;word=((const U*)p)[at];}
 return word>>(8*(i&7));}
};
// Set of ASCII characters.
struct Set{
 U lo=0,hi=0;
 __host__ D constexpr Set(const char*p){for(;*p;p++)(*p<64?lo:hi)|=1ull<<(*p&63);}
 D bool has(char c)const{return c>=0&&((c<64?lo:hi)>>(c&63)&1);}
};
// The first quote, # or slash from i on, or to. It may stop early, never late.
D inline int skip(const char*p,int i,int to){
 constexpr U ones=~0ull/255;
 auto zero=[](U v){return (v-ones)&~v&(ones<<7);};
 for(int w=i>>3;w*8<to;w++){
 U v=((const U*)p)[w],hit=zero(v^ones*'"')|zero(v^ones*'#')|zero(v^ones*'\'')|zero(v^ones*'/');
 if(w==i>>3)hit&=~0ull<<(8*(i&7));
 if(hit)return min(to,w*8+(__ffsll(hit)-1)/8);}
 return to;}
enum {Plain=1<<30,Lost=-1,Failed=-2};
// Scans chunk k. Returns the chunk it ends at, with Plain if it passed no other start.
// A guess finds every byte marked as code, looks no further than limit, writes only up to the next
// start, and leaves errors to the final scan.
D __noinline__ int scanSpecial(Source&g,const Chunks&q,int k,Map*prefix,int limit,bool final){
 enum {StackBrace=1,StackNormal=2,StackBlock=3};
 int*stack=q.stack+129*k;
 int sp=0,n=g.n,i=q.start[k],m=k+1,end=min(n,limit);
 while(m<q.count&&q.start[m]<0)m++;
 int mark=m<q.count?q.start[m]:n,edge=final?n:mark;
 bool skipped=false;
 Window s{g.s};
 auto put=[&](int at,Map v){if(at<edge)prefix[at]=v;};
 auto markSpan=[&](int lo,int hi,Map v){for(int z=lo;z<min(hi,edge);z++)prefix[z]=v;};
 auto fail=[&](int code,int at){if(final)g.error(code,g.bytes+at);return Failed;};
 // Mode: 0=Code, 1=NormalString, 2=BlockString
 int mode=0;bool lineStart=false;
 if(!i&&bom(g)){markSpan(0,3,Code);i=3;}
 if(k==0&&i+1<n&&s[i]=='#'&&s[i+1]=='!'){
  while(i<n&&s[i]!='\n'&&s[i]!='\r')put(i++,Comment);}
 for(;;){
  if(i>=mark&&mode==0&&sp==0){
   while(m<q.count&&q.start[m]<i){skipped|=q.start[m]>=0;m++;}
   if(m<q.count&&q.start[m]==i)return m|(skipped?0:Plain);
   mark=m<q.count?q.start[m]:n;}
  if(i>=end)break;
  // Most bytes only repeat the state. A letter before a quote or # may open a string.
  if(mode==0){
   constexpr Set stop{"\"#'/{}\\"},next{"\"#"};
   int to=sp?end:min(mark,end),from=i;
   if(!final&&!sp){
    i=skip(g.s,i,to);
    if(i>from&&i<to&&next.has(s[i]))i--;
   }else for(;i<to&&!stop.has(s[i])&&!next.has(s[i+1]);)put(i++,Code);
   if(i>=mark&&!sp)continue;
  }else if(!lineStart){
   constexpr Set stop{"\"$\\\r\n"};
   Map same=mode==1?String:BlockText;
   while(i<end&&!stop.has(s[i]))put(i++,same);}
  if(i>=end)break;
  char c=s[i],b=i+1<n?s[i+1]:0;
  if(mode==0){
   if(sp==0&&c=='/'&&b=='/'){
    while(i<n&&s[i]!='\n'&&s[i]!='\r')put(i++,Comment);
    continue;}
   if(sp>0&&((c=='/'&&(b=='/'||b=='*'))||c==92))return fail(1,i);
   if(c==39){
    put(i++,Code);
    while(i<end){
     char x=s[i];put(i++,Character);
     if(x==92&&i<n){put(i++,Character);continue;}
     if(x==39)break;}
    continue;}
   // Raw identifier r#<ident>: keep as normal Code so r#b"..." is not a byte string.
   if(c=='r'&&b=='#'&&i+2<n&&(!i||!word(s[i-1]))){
    char c2=s[i+2];
    if((word(c2)&&!digit(c2))||(unsigned char)c2>=128){
     put(i++,Code);put(i++,Code);
     while(i<n&&(word(s[i])||(unsigned char)s[i]>=128))put(i++,Code);
     continue;}}
   // Raw string: r"...", r#"..."#, r##"..."##
   if(c=='r'&&(!i||!word(s[i-1]))&&(b=='"'||b=='#')){
    int q=i+1;while(q<n&&s[q]=='#')q++;
    if(q<n&&s[q]=='"'){
     int hashes=q-i-1,openLen=hashes+2;
     put(i,(Map(openLen)<<4)|OpenSpecial);
     markSpan(i+1,q+1,SkipSpecial);
     int j=q+1;bool closed=false;
     while(j<end){
      if(s[j]=='"'){
       int k=0;while(k<hashes&&j+1+k<n&&s[j+1+k]=='#')k++;
       if(k==hashes){
        put(j,(Map(hashes+1)<<4)|OpenSpecial);
        markSpan(j+1,j+1+hashes,SkipSpecial);
        i=j+1+hashes;closed=true;break;}}
      put(j++,RawText);}
     if(!closed)return end<n?Lost:fail(1,i);
     continue;}}
   // Byte string: b"..."
   if(c=='b'&&b=='"'&&(!i||!word(s[i-1]))){
    if(i+3<n&&s[i+2]=='"'&&s[i+3]=='"')return fail(3,i);
    put(i,(2u<<4)|OpenSpecial);put(i+1,SkipSpecial);
    int j=i+2;bool closed=false;
    while(j<end){
     char x=s[j];
     if(x=='"'){put(j,(1u<<4)|OpenSpecial);i=j+1;closed=true;break;}
     if((unsigned char)x>=128)return fail(1,j);
     if(x==92){
      if(j+1>=n)return fail(1,j);
      char e=s[j+1];
      if(e=='x'){
       if(j+3>=n||literal::hexDigit(s[j+2])<0||literal::hexDigit(s[j+3])<0)return fail(1,j);
       markSpan(j,j+4,ByteText);j+=4;continue;}
      if(e=='u'||e=='$')return fail(1,j);
      int scalar,next=literal::escape(g.s,j,n,scalar);
      if(next<0)return fail(1,j);
      markSpan(j,next,ByteText);j=next;continue;}
     put(j++,ByteText);}
    if(!closed)return end<n?Lost:fail(1,i);
    continue;}
   // C string: c"..."
   if(c=='c'&&b=='"'&&(!i||!word(s[i-1]))){
    if(i+3<n&&s[i+2]=='"'&&s[i+3]=='"')return fail(3,i);
    put(i,(2u<<4)|OpenSpecial);put(i+1,SkipSpecial);
    int j=i+2;bool closed=false;
    while(j<end){
     char x=s[j];
     if(x=='"'){put(j,(1u<<4)|OpenSpecial);i=j+1;closed=true;break;}
     if(x==0)return fail(1,j);
     if(x==92){
      int scalar,next=literal::escape(g.s,j,n,scalar);
      if(next<0||scalar==0)return fail(1,j);
      markSpan(j,next,CstrText);j=next;continue;}
     if(x=='$'&&j+1<n){
      char x1=s[j+1];
      if(x1=='$'){markSpan(j,j+2,CstrText);j+=2;continue;}
      if(x1=='{'||x1=='_'||(x1>='a'&&x1<='z')||(x1>='A'&&x1<='Z'))return fail(1,j);}
     put(j++,CstrText);}
    if(!closed)return end<n?Lost:fail(1,i);
    continue;}
   // Block string: """\n...\n"""
   if(c=='"'&&b=='"'&&i+2<n&&s[i+2]=='"'){
    put(i,(3u<<4)|OpenSpecial);put(i+1,SkipSpecial);put(i+2,SkipSpecial);
    int j=i+3;
    while(j<n&&(s[j]==' '||s[j]=='\t'))put(j++,SkipSpecial);
    if(j>=n||(s[j]!='\n'&&s[j]!='\r'))return fail(3,j<n?j:i);
    if(s[j]=='\r'&&j+1<n&&s[j+1]=='\n'){put(j++,SkipSpecial);put(j++,SkipSpecial);}
    else put(j++,SkipSpecial);
    i=j;mode=2;lineStart=true;continue;}
   // Ordinary string: "..."
   if(c=='"'){put(i++,Code);mode=1;continue;}
   // Braces inside interpolation holes
   if(sp>0&&c=='{'){
    if(sp>=128)return fail(8,i);
    stack[sp++]=StackBrace;put(i++,Code);continue;}
   if(sp>0&&c=='}'){
    put(i++,Code);
    int top=stack[--sp];
    if(top==StackNormal)mode=1;
    else if(top==StackBlock){mode=2;lineStart=false;}
    continue;}
   put(i++,Code);
  }else if(mode==1){
   if(c=='"'){put(i++,String);mode=0;continue;}
   if(c==92||(c=='$'&&b=='$')){
    put(i++,String);if(i<n)put(i++,Escape);continue;}
   if(c=='$'&&b=='{'){
    if(sp>=128)return fail(8,i);
    stack[sp++]=StackNormal;put(i++,Nested);put(i++,Expr);mode=0;continue;}
   put(i++,String);
  }else{
   // Block string mode
   if(lineStart){
    int j=i;while(j<n&&(s[j]==' '||s[j]=='\t'))j++;
    if(j+2<n&&s[j]=='"'&&s[j+1]=='"'&&s[j+2]=='"'){
     if(j+3<n&&s[j+3]=='"')return fail(3,j+3);
     markSpan(i,j,SkipSpecial);
     put(j,(3u<<4)|OpenSpecial);put(j+1,SkipSpecial);put(j+2,SkipSpecial);
     i=j+3;mode=0;lineStart=false;continue;}
    lineStart=false;}
   if(c=='\r'||c=='\n'){
    put(i++,BlockText);
    if(c=='\r'&&i<n&&s[i]=='\n')put(i++,BlockText);
    lineStart=true;continue;}
   if(c=='"'&&b=='"'&&i+2<n&&s[i+2]=='"')return fail(3,i);
   if(c==92){
    put(i++,BlockText);if(i<n)put(i++,BlockText);continue;}
   if(c=='$'&&b=='$'){
    put(i++,BlockText);put(i++,BlockText);continue;}
   if(c=='$'&&b=='{'){
    if(sp>=128)return fail(8,i);
    stack[sp++]=StackBlock;put(i++,Nested);put(i++,Expr);mode=0;continue;}
   put(i++,BlockText);
  }
 }
 if(end<n)return Lost;
 if(mode!=0||sp!=0)return fail(1,n-1);
 return q.count|(skipped?0:Plain);
}
// A chunk without a newline has start -1 and belongs to the one before it.
KERNEL void splitSpecial(Source g,Chunks q){
 INDEX;if(!g.r->special||i>=q.count)return;
 int p=i*q.size,end=min(g.n,p+q.size);q.live[i]=0;
 Window s{g.s};if(i)while(p<end&&s[p-1]!='\n')p++;
 q.start[i]=p<end||!i?p:-1;}
// One chunk per warp, since neighbours diverge.
#define CHUNK int k=blockIdx.x*(blockDim.x/32)+threadIdx.x/32;if(!g.r->special||threadIdx.x%32||k>=q.count)return
KERNEL void guessSpecial(Source g,Chunks q,Map*prefix){
 CHUNK;if(q.start[k]>=0)q.next[k]=scanSpecial(g,q,k,prefix,q.start[k]+max(8*q.size,2048),false);}
// Follows the chunks from the first, a block of them at a time where each ends at the next.
KERNEL void followSpecial(Source g,Chunks q,Map*prefix){
 if(!g.r->special)return;
 __shared__ int stop;
 int lane=threadIdx.x;
 for(int at=0;at<q.count;){
 int j=at+lane;
 bool in=j<q.count,used=in&&q.start[j]>=0,plain=!used||(q.next[j]>=0&&(q.next[j]&Plain));
 if(__syncthreads_and(plain)){if(used)q.live[j]=1;at+=blockDim.x;continue;}
 // The first chunk that ends elsewhere says where to go on.
 if(!lane)stop=q.count;
 __syncthreads();
 if(!plain)atomicMin(&stop,j);
 __syncthreads();
 int last=stop;
 if(used&&j<=last)q.live[j]=1;
 __syncthreads();
 if(!lane){
 int to=q.next[last];
 if(to==Lost)to=scanSpecial(g,q,last,prefix,g.n,false);
 stop=to<0?q.count:to&~Plain;}
 __syncthreads();at=stop;__syncthreads();}}
// Guesses that were right and ended at the next start are already in place.
KERNEL void writeSpecial(Source g,Chunks q,Map*prefix){
 CHUNK;if(q.live[k]&&(q.next[k]<0||!(q.next[k]&Plain)))scanSpecial(g,q,k,prefix,g.n,true);}
